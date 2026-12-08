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
    public func respond(to utterance: String, systemPrompt: String, tools: [AgentTool], executor: AgentToolExecutor,
                        limits: AgentLimits) async throws -> String {
        if let reason = AppleOnDeviceAvailability.check() { throw HomeAgentError.modelUnavailable(reason) }
        let bridges = try tools.map { try AppleToolBridge(definition: $0.definition, executor: executor) }
        let session = LanguageModelSession(model: .default, tools: bridges, instructions: systemPrompt)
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
}

#endif
