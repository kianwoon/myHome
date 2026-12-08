// Typed failures of the agent. The case IS the message: the app words what
// the user sees (and localises it) by switching on the case, so no sentences
// live here; `errorDescription` is just the case name and its values, for
// logs. Nothing carries an API key or a response body (a provider can echo
// the key in an error page, so bodies are never quoted).
import Foundation

/// Why the Apple on-device model cannot run right now.
public enum ModelUnavailableReason: Equatable, Sendable {
    /// FoundationModels is not in this SDK/platform.
    case frameworkMissing
    /// The OS is older than the framework.
    case osTooOld
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    case other
}

/// A provider (or its configuration) that cannot serve a request.
public enum ProviderFailure: Error, Equatable, LocalizedError, Sendable {
    case invalidBaseURL
    case noModel
    case missingKey
    /// The key holds characters that cannot travel in an HTTP header.
    case keyNotHeaderSafe
    case rejectedKey(status: Int)
    case notFound
    case rateLimited
    case serverError(status: Int)
    case httpStatus(Int)
    case timedOut
    case offline
    case unreachable
    case network(code: Int)
    case notJSON
    case emptyReply
    case outOfTokens

    public var errorDescription: String? { String(describing: self) }

    static func status(_ code: Int) -> ProviderFailure {
        switch code {
        case 401, 403: return .rejectedKey(status: code)
        case 404: return .notFound
        case 429: return .rateLimited
        case 500...599: return .serverError(status: code)
        default: return .httpStatus(code)
        }
    }
}

public enum HomeAgentError: Error, Equatable, LocalizedError, Sendable {
    /// Apple on-device was chosen but cannot run; the app says "choose another model in Settings".
    case modelUnavailable(ModelUnavailableReason)
    /// A tool's JSON schema has a shape the Apple on-device bridge cannot express.
    case toolSchemaUnsupported(tool: String)
    /// The model kept calling tools past the step limit.
    case stepsExhausted(limit: Int)
    case emptyReply
    case cancelled
    /// The model session failed (the framework's own message, key-free).
    case modelFailed(String)

    public var errorDescription: String? { String(describing: self) }
}
