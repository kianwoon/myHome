import AppIntents
import Foundation
import OSLog

/// "Ask MyHome ...": runs the home agent headless and says its short answer.
struct AskMyHomeIntent: AppIntent {
    static var title: LocalizedStringResource = "intent.ask.title"
    static var description = IntentDescription("intent.ask.description")
    static var openAppWhenRun = false

    @Parameter(title: "intent.ask.request", requestValueDialog: IntentDialog("intent.ask.prompt"))
    var request: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let services = HomeServices.shared
        var record = SiriRequestRecord(request: request)
        // Saved before the work starts, so a request that hangs or is ended by the system leaves a trace too.
        record.save()
        await services.prepareForRequest()
        record.noteHome(services)
        do {
            let reply = try await services.makeRunner().run(request)
            record.finish(outcome: reply.detailText)
            return .result(dialog: IntentDialog(stringLiteral: reply.spokenText))
        } catch {
            record.finish(outcome: String(describing: error))
            // Said aloud as-is: the Settings hint is on the Voice tab, so the wording stays short.
            return .result(dialog: IntentDialog(stringLiteral: AgentErrorText.message(for: error).text))
        }
    }
}

/// The last request Siri handed over and what the app had to answer it with. Siri runs headless, so a
/// wrong answer cannot be explained afterwards without this. One file, on this device only, replaced
/// by the next request.
struct SiriRequestRecord: Codable {
    private static let fileName = "last-siri-request.json"
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "siri")

    let request: String
    let started: Date
    var prepared: Date?
    var finished: Date?
    var tuyaSignedIn: Bool?
    /// Why the last device list load failed; nil when it did not.
    var tuyaError: String?
    /// Every name the assistant could match.
    var names: [String]?
    /// The reply with every tool call and its result, or the error.
    var outcome: String?

    init(request: String) {
        self.request = request
        started = Date()
    }

    @MainActor
    mutating func noteHome(_ services: HomeServices) {
        prepared = Date()
        tuyaSignedIn = services.isTuyaConnected
        tuyaError = services.context.tuya?.errorCode ?? services.context.tuya?.reach.lastMiss
        names = HomeTargets(context: services.context).all.map(\.name)
        save()
    }

    mutating func finish(outcome: String) {
        finished = Date()
        self.outcome = outcome
        save()
    }

    func save() {
        do {
            let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            // Readable while the phone is locked, which is when Siri is often used.
            try encoder.encode(self).write(to: folder.appendingPathComponent(Self.fileName),
                                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            Self.log.error("could not save the Siri request record: \(error.localizedDescription, privacy: .public)")
        }
    }
}
