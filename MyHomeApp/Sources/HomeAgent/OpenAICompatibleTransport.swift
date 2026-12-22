// AgentTransport on any OpenAI-compatible chat-completions server (OpenRouter,
// OpenAI, DeepSeek, a local server). Base URL and model come from the user's
// ModelProvider; the API key is read from the Keychain at call time (never
// cached, logged, or put in an error). Native function calling; tool-call
// lines a model writes into its text are still recovered by the mapping.
// Failures are typed (ProviderFailure) and never quote the response body.
import Foundation

@MainActor
public final class OpenAICompatibleTransport: AgentTransport {
    /// Path of the chat-completions endpoint under the provider's base URL.
    public static let endpointPath = "chat/completions"

    private let provider: ModelProvider
    private let keys: AgentKeyStore
    private let session: URLSession
    private let maxTokens: Int?
    /// Configured name of the conversation-id header (nil = none sent).
    private let conversationHeader: String?
    public var requestTimeout: TimeInterval
    public var conversationID: String?

    /// `maxTokens` nil leaves the limit to the provider. `conversationID` nil starts a new
    /// conversation (one id for every request this transport sends).
    public init(provider: ModelProvider, keys: AgentKeyStore, session: URLSession, requestTimeout: TimeInterval, maxTokens: Int? = nil,
                conversationHeader: String? = nil, conversationID: String? = nil) {
        self.provider = provider
        self.keys = keys
        self.session = session
        self.requestTimeout = requestTimeout
        self.maxTokens = maxTokens
        self.conversationHeader = conversationHeader
        self.conversationID = conversationID ?? ConversationHeader.newID()
    }

    public var toolWire: AgentToolWire { .native }

    /// What stops a request being sent (configuration or key); nil when it can be.
    public var unavailableFailure: ProviderFailure? {
        if let problem = provider.configurationProblem { return problem }
        guard let account = provider.keychainAccount else { return nil }
        guard let key = keys.key(account: account), !key.isEmpty else { return .missingKey }
        return Self.isHeaderSafe(key) ? nil : .keyNotHeaderSafe
    }

    public var unavailableReason: String? { unavailableFailure.map { String(describing: $0) } }

    public func complete(_ messages: [AgentMessage], tools: [AgentToolDefinition]) async throws -> AgentTurn {
        if let failure = unavailableFailure { throw failure }
        let request = try makeRequest(messages, tools: tools)
        let root = try await send(request)
        do {
            return try OpenAIChatMapping.turn(from: root, wire: .native)
        } catch let reason as OpenAIChatMapping.ReplyError {
            throw reason == .outOfTokens ? ProviderFailure.outOfTokens : ProviderFailure.emptyReply
        }
    }

    // MARK: - Request

    func makeRequest(_ messages: [AgentMessage], tools: [AgentToolDefinition]) throws -> URLRequest {
        guard let base = provider.resolvedBaseURL, let model = provider.modelID else { throw ProviderFailure.invalidBaseURL }
        let body = OpenAIChatMapping.body(messages: messages, tools: tools, wire: .native, model: model, maxTokens: maxTokens, textPrompt: nil)
        var request = URLRequest(url: base.appendingPathComponent(Self.endpointPath), timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let account = provider.keychainAccount, let key = keys.key(account: account), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        }
        ConversationHeader.apply(name: conversationHeader, id: conversationID, to: &request)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Sends and returns a 2xx reply's JSON object; errors carry a status or code, never a body.
    private func send(_ request: URLRequest) async throws -> [String: Any] {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw Self.failure(for: error)
        } catch {
            if Task.isCancelled { throw HomeAgentError.cancelled }
            throw ProviderFailure.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw ProviderFailure.notJSON }
        guard (200..<300).contains(http.statusCode) else { throw ProviderFailure.status(http.statusCode) }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ProviderFailure.notJSON }
        return root
    }

    static func failure(for error: URLError) -> Error {
        switch error.code {
        case .cancelled: return HomeAgentError.cancelled
        case .timedOut: return ProviderFailure.timedOut
        case .notConnectedToInternet, .networkConnectionLost: return ProviderFailure.offline
        case .cannotFindHost, .cannotConnectToHost: return ProviderFailure.unreachable
        default: return ProviderFailure.network(code: error.code.rawValue)
        }
    }

    /// Visible ASCII only: anything else could split or corrupt the header.
    static func isHeaderSafe(_ key: String) -> Bool {
        key.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }
}
