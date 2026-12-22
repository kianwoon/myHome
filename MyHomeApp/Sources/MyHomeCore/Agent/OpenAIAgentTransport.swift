// AgentTransport on an OpenAI-compatible chat-completions server (OpenAI,
// OpenRouter, DeepSeek, local servers, proxies). Native function calling
// (`tools` / `tool_calls` / role "tool") when the provider passes it through;
// otherwise the text protocol. Reasoning models are handled: `<think>` blocks
// are stripped, `reasoning_content` is captured and echoed back on the same
// turn (DeepSeek thinking mode requires it), and an empty reply with
// finish_reason "length" is reported as running out of tokens. The request /
// reply mapping itself is HomeAgent's OpenAIChatMapping (shared with iOS).
import Foundation

@MainActor
public final class OpenAIAgentTransport: AgentTransport {
    private let defaults: UserDefaults
    private let secrets: SecretStore
    private let session: URLSession
    /// Bound on one request; the agent sets it from its limits.
    public var requestTimeout: TimeInterval
    /// The agent's current conversation (sent when a conversation header is configured).
    public var conversationID: String?
    /// Overrides the user's max-token setting (the probe keeps it small).
    public var maxTokensOverride: Int?
    /// Set when the provider rejected a request carrying `tools`: text from then on.
    private(set) var fellBackToText = false
    private let preferred: AppSettings.ToolCallMode?

    public init(defaults: UserDefaults = .standard, secrets: SecretStore = KeychainSecretStore(),
                session: URLSession = CloudPlanner.makeSession(),
                requestTimeout: TimeInterval = AppSettings.defaultHousekeeperRequestTimeout,
                preferred: AppSettings.ToolCallMode? = nil) {
        self.defaults = defaults
        self.secrets = secrets
        self.session = session
        self.requestTimeout = requestTimeout
        self.preferred = preferred
    }

    public var unavailableReason: String? { AgentHTTP.Context.resolve(defaults: defaults, secrets: secrets).problem }

    public var toolWire: AgentToolWire {
        if fellBackToText { return .text }
        switch preferred ?? AppSettings.housekeeperToolMode(from: defaults) {
        case .text: return .text
        case .native: return .native
        case .auto:
            return defaults.string(forKey: AppSettings.housekeeperProbedModeKey) == AgentToolWire.text.rawValue ? .text : .native
        }
    }

    public func complete(_ messages: [AgentMessage], tools: [AgentToolDefinition]) async throws -> AgentTurn {
        let context = AgentHTTP.Context.resolve(defaults: defaults, secrets: secrets)
        if let problem = context.problem {
            AppLog.assistant.info("housekeeper transport unavailable: \(context.secret.logSummary, privacy: .public)")
            throw AgentTransportError.unavailable(problem)
        }
        let wire = toolWire
        do {
            return try await send(messages, tools: tools, wire: wire, context: context)
        } catch let status as AgentHTTP.Status {
            guard wire == .native, !tools.isEmpty, status.mayBeToolRejection else { throw AgentTransportError.failed(status.message) }
            // The provider refused the request with tools: say so once, then use the text protocol.
            AppLog.assistant.notice("housekeeper: provider answered HTTP \(status.code, privacy: .public) to native tool calls; switching to the text protocol")
            fellBackToText = true
            do {
                return try await send(messages, tools: tools, wire: .text, context: context)
            } catch let again as AgentHTTP.Status {
                throw AgentTransportError.failed(again.message)
            }
        }
    }

    // MARK: - Request

    private func send(_ messages: [AgentMessage], tools: [AgentToolDefinition], wire: AgentToolWire, context: AgentHTTP.Context) async throws -> AgentTurn {
        let body = Self.body(messages: messages, tools: tools, wire: wire, model: context.config.model,
                             maxTokens: maxTokensOverride ?? context.config.maxTokens)
        let request = try AgentHTTP.request(context: context, body: body, timeout: requestTimeout, conversationID: conversationID)
        let root = try await AgentHTTP.send(request, session: session, key: context.key)
        return try Self.turn(from: root, wire: wire)
    }

    static func body(messages: [AgentMessage], tools: [AgentToolDefinition], wire: AgentToolWire, model: String, maxTokens: Int) -> [String: Any] {
        OpenAIChatMapping.body(messages: messages, tools: tools, wire: wire, model: model, maxTokens: maxTokens,
                               textPrompt: TextToolProtocol.render)
    }

    static func wireMessages(_ messages: [AgentMessage], tools: [AgentToolDefinition], wire: AgentToolWire) -> [[String: Any]] {
        OpenAIChatMapping.wireMessages(messages, tools: tools, wire: wire, textPrompt: TextToolProtocol.render)
    }

    // MARK: - Reply

    static func turn(from root: [String: Any], wire: AgentToolWire) throws -> AgentTurn {
        do {
            return try OpenAIChatMapping.turn(from: root, wire: wire)
        } catch let reason as OpenAIChatMapping.ReplyError {
            let choice = (root["choices"] as? [[String: Any]])?.first
            let finish = choice?["finish_reason"] as? String
            let completion = AgentHTTP.usage(from: root)?.completionTokens
            AppLog.assistant.info("housekeeper reply had no text: keys=\(root.keys.sorted().joined(separator: ","), privacy: .public) finish=\(finish ?? "none", privacy: .public) completion_tokens=\(completion.map(String.init) ?? "none", privacy: .public)")
            throw AgentTransportError.failed(reason == .outOfTokens ? CloudPlanner.outOfTokensMessage : CloudPlanner.emptyReplyMessage)
        }
    }

    static func nativeCalls(_ value: Any?) -> [AgentToolCall] { OpenAIChatMapping.nativeCalls(value) }
}
