import Foundation
import HomeAgent

/// Plain-language, localized wording for everything the agent and the speech
/// layer can fail with. The cases carry no sentences; this is where they are
/// worded (see the string catalog), and where "choose another model in
/// Settings" is decided.
enum AgentErrorText {
    struct Message: Equatable {
        let text: String
        /// True when the fix is in the model settings (offers the Settings button).
        let needsModelSettings: Bool
    }

    static func message(for error: Error) -> Message {
        switch error {
        case let error as HomeAgentError: return message(for: error)
        case let error as ProviderFailure: return message(for: error)
        case HomeServices.AgentFailure.notConfigured: return plain(String(localized: "error.agent.config"))
        case HomeServices.AgentFailure.sharingNotAllowed(let name):
            return settings(String(localized: "error.provider.consent \(name)"))
        case let error as SpeechError: return plain(error.text)
        case is AgentTransportError: return plain(String(localized: "error.provider.network"))
        default: return plain(String(localized: "error.agent.generic"))
        }
    }

    /// Why Apple on-device cannot run, in one clause.
    static func reason(_ reason: ModelUnavailableReason) -> String {
        switch reason {
        case .frameworkMissing, .osTooOld: return String(localized: "model.apple.reason.os")
        case .deviceNotEligible: return String(localized: "model.apple.reason.device")
        case .appleIntelligenceNotEnabled: return String(localized: "model.apple.reason.disabled")
        case .modelNotReady: return String(localized: "model.apple.reason.notReady")
        case .other: return String(localized: "model.apple.reason.other")
        }
    }

    private static func plain(_ text: String) -> Message { Message(text: text, needsModelSettings: false) }

    private static func settings(_ text: String) -> Message { Message(text: text, needsModelSettings: true) }

    private static func message(for error: HomeAgentError) -> Message {
        switch error {
        case .modelUnavailable(let why):
            return settings(String(localized: "error.model.unavailable \(reason(why))"))
        case .toolSchemaUnsupported: return settings(String(localized: "error.agent.tools"))
        case .stepsExhausted: return plain(String(localized: "error.agent.steps"))
        case .emptyReply: return plain(String(localized: "error.agent.empty"))
        case .cancelled: return plain(String(localized: "error.agent.cancelled"))
        case .modelFailed: return plain(String(localized: "error.agent.modelFailed"))
        }
    }

    private static func message(for failure: ProviderFailure) -> Message {
        switch failure {
        case .invalidBaseURL: return settings(String(localized: "error.provider.url"))
        case .noModel: return settings(String(localized: "error.provider.noModel"))
        case .missingKey: return settings(String(localized: "error.provider.missingKey"))
        case .keyNotHeaderSafe: return settings(String(localized: "error.provider.keyFormat"))
        case .rejectedKey(let status): return settings(String(localized: "error.provider.rejected \(status)"))
        case .notFound: return settings(String(localized: "error.provider.notFound"))
        case .rateLimited: return plain(String(localized: "error.provider.rateLimited"))
        case .serverError(let status), .httpStatus(let status):
            return plain(String(localized: "error.provider.status \(status)"))
        case .timedOut: return plain(String(localized: "error.provider.timeout"))
        case .offline: return plain(String(localized: "error.provider.offline"))
        case .unreachable, .network: return plain(String(localized: "error.provider.network"))
        case .notJSON, .emptyReply: return plain(String(localized: "error.provider.badReply"))
        case .outOfTokens: return plain(String(localized: "error.provider.outOfTokens"))
        }
    }
}
