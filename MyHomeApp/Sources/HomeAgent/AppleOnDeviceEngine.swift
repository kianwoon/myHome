// The Apple on-device model (FoundationModels, iOS/macOS 26+) as an AgentEngine.
// A LanguageModelSession drives its own tool loop, so this engine hands it the
// AgentTools bridged as FoundationModels tools; every call still goes through
// the shared AgentToolExecutor (budget, counting, log). The framework is
// optional at compile time (#if canImport) and at run time (@available): when
// the model cannot run, `AppleOnDeviceAvailability.check()` says why as a typed
// reason and the app shows "choose another model in Settings".
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum AppleOnDeviceAvailability {
    /// Why the on-device model cannot run right now; nil when it can.
    public static func check() -> ModelUnavailableReason? {
        #if canImport(FoundationModels)
        guard #available(iOS 26, macOS 26, *) else { return .osTooOld }
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return .deviceNotEligible
            case .appleIntelligenceNotEnabled: return .appleIntelligenceNotEnabled
            case .modelNotReady: return .modelNotReady
            @unknown default: return .other
            }
        @unknown default:
            return .other
        }
        #else
        return .frameworkMissing
        #endif
    }
}

#if canImport(FoundationModels)

@available(iOS 26, macOS 26, *)
@MainActor
public final class AppleOnDeviceEngine: AgentEngine {
    public init() {}

    /// The session runs on the device, so `limits.requestTimeout` does not apply;
    /// the call budget of the executor bounds the tool use.
    public func respond(to utterance: String, history: [AgentMessage], systemPrompt: String, tools: [AgentTool],
                        executor: AgentToolExecutor, limits: AgentLimits) async throws -> String {
        if let reason = AppleOnDeviceAvailability.check() { throw HomeAgentError.modelUnavailable(reason) }
        let bridges = try tools.map { try AppleToolBridge(definition: $0.definition, executor: executor) }
        let session = LanguageModelSession(model: .default, tools: bridges,
                                           transcript: Self.transcript(systemPrompt: systemPrompt, bridges: bridges, history: history))
        do {
            let text = try await session.respond(to: utterance).content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw HomeAgentError.emptyReply }
            return text
        } catch let error as LanguageModelSession.GenerationError {
            if case .assetsUnavailable = error { throw HomeAgentError.modelUnavailable(.modelNotReady) }
            throw HomeAgentError.modelFailed(error.localizedDescription)
        } catch is CancellationError {
            throw HomeAgentError.cancelled
        }
    }

    /// The instructions entry (system prompt and tool definitions) followed by
    /// the earlier user / assistant exchanges as prompt and response entries.
    static func transcript(systemPrompt: String, bridges: [AppleToolBridge], history: [AgentMessage]) -> Transcript {
        func text(_ content: String) -> [Transcript.Segment] { [.text(.init(content: content))] }
        var entries: [Transcript.Entry] = [
            .instructions(.init(segments: text(systemPrompt), toolDefinitions: bridges.map { .init(tool: $0) }))]
        for message in history {
            switch message {
            case .user(let content): entries.append(.prompt(.init(segments: text(content))))
            case .assistant(let content, _, _): entries.append(.response(.init(assetIDs: [], segments: text(content))))
            case .system, .tool: continue
            }
        }
        return Transcript(entries: entries)
    }
}

#endif
