import Foundation
import HomeAgent

/// One exchange on the Voice tab. `reply` and `detail` stay nil until the agent answers.
struct VoiceTurn: Identifiable, Equatable {
    let id = UUID()
    let request: String
    var reply: String?
    var detail: String?
    /// The items the agent's tools wrote to for this request (`HomeActionLog`); their tiles show under the reply.
    var itemKeys: [String] = []
}

/// Something to tell the user, with the button that fixes it (if any).
struct VoiceIssue: Equatable {
    let text: String
    let needsModelSettings: Bool
    let needsSystemSettings: Bool
}

/// The Voice tab's brain: press-to-talk, the typed fallback, the agent call,
/// the spoken reply, and a short in-session history (the last N exchanges,
/// N from config) passed to the agent as context.
@MainActor
final class VoiceModel: ObservableObject {
    @Published private(set) var turns: [VoiceTurn] = []
    @Published private(set) var busy = false
    @Published private(set) var issue: VoiceIssue?

    let listener: SpeechListener
    let speaker: SpeechSpeaker
    private let services: HomeServices
    private let voice: VoiceConfig
    private var pressTask: Task<Void, Never>?
    /// One id per conversation (sent to providers that require it); a cleared screen starts a new one.
    private var conversationID = ConversationHeader.newID()

    init(services: HomeServices, voice: VoiceConfig) {
        self.services = services
        self.voice = voice
        listener = SpeechListener(voice: voice)
        speaker = SpeechSpeaker(config: voice)
    }

    // MARK: - Press to talk

    func pressBegan() {
        guard pressTask == nil, !busy else { return }
        speaker.stop()
        issue = nil
        pressTask = Task {
            do { try await listener.start() } catch { present(error) }
        }
    }

    func pressEnded() {
        guard let started = pressTask else { return }
        pressTask = nil
        Task {
            await started.value
            guard listener.isListening else { return }
            let text = await listener.finish()
            if text.isEmpty { present(SpeechError.nothingHeard) } else { await send(text) }
        }
    }

    // MARK: - Requests

    /// Runs `text` through the agent, shows the detail, speaks the outcome.
    func send(_ text: String) async {
        let request = text.trimmed
        guard !request.isEmpty, !busy else { return }
        issue = nil
        busy = true
        defer { busy = false }
        services.sync?.requestArrived()
        let history = HomeServices.history(
            turns.compactMap { turn in turn.reply.map { (turn.request, $0) } }, limit: voice.historyTurns)
        turns.append(VoiceTurn(request: request))
        let index = turns.count - 1
        do {
            let log = HomeActionLog()
            let reply = try await services.makeRunner(log: log, conversationID: conversationID).run(request, history: history)
            turns[index].reply = reply.spokenText
            turns[index].detail = reply.detailText
            turns[index].itemKeys = log.keys
            speaker.speak(reply.spokenText)
        } catch {
            turns.remove(at: index)
            present(error)
        }
    }

    func clear() {
        speaker.stop()
        turns = []
        issue = nil
        conversationID = ConversationHeader.newID()
    }

    private func present(_ error: Error) {
        if let speech = error as? SpeechError {
            issue = VoiceIssue(text: speech.text, needsModelSettings: false, needsSystemSettings: speech.needsSystemSettings)
        } else {
            let message = AgentErrorText.message(for: error)
            issue = VoiceIssue(text: message.text, needsModelSettings: message.needsModelSettings, needsSystemSettings: false)
        }
    }
}
