// The entry point the app (or a Siri App Intent) calls: an utterance in, a
// short spoken reply plus detail text out. The runner owns the limits and the
// system prompt (both from HomeAgentSettings), builds one tool executor per
// request, and lets the engine (transport loop or Apple on-device) do the
// model work. Spoken text is the outcome only; the detail (what each tool
// reported) is for the screen.
import Foundation

/// What a request produced.
public struct AgentReply: Equatable, Sendable {
    /// The outcome, short enough to speak.
    public let spokenText: String
    /// The full answer plus one line per tool call (for display).
    public let detailText: String
    public let toolCallsUsed: Int

    public init(spokenText: String, detailText: String, toolCallsUsed: Int) {
        self.spokenText = spokenText
        self.detailText = detailText
        self.toolCallsUsed = toolCallsUsed
    }
}

@MainActor
public final class HomeAgentRunner {
    public var engine: AgentEngine
    public var settings: HomeAgentSettings
    public var tools: [AgentTool]

    public init(engine: AgentEngine, settings: HomeAgentSettings, tools: [AgentTool]) {
        self.engine = engine
        self.settings = settings
        self.tools = tools
    }

    /// Convenience for a chat transport (the loop engine).
    public convenience init(transport: AgentTransport, settings: HomeAgentSettings, tools: [AgentTool]) {
        self.init(engine: TransportLoopEngine(transport: transport), settings: settings, tools: tools)
    }

    /// Runs one request. `history` is the earlier exchanges (user and assistant
    /// messages, oldest first) the model sees as context; the runner keeps none itself.
    /// Throws `HomeAgentError`, `ProviderFailure` or `AgentTransportError`.
    public func run(_ utterance: String, history: [AgentMessage] = []) async throws -> AgentReply {
        let executor = AgentToolExecutor(tools: tools, maxToolCalls: settings.maxToolCalls, messages: settings.toolMessages)
        let limits = AgentLimits(maxSteps: settings.maxSteps, requestTimeout: settings.requestTimeoutSeconds)
        let text = try await engine.respond(to: utterance, history: history, systemPrompt: settings.systemPrompt,
                                            tools: tools, executor: executor, limits: limits)
        let records = await executor.records
        let used = await executor.callsUsed
        let lines = records.map { "\($0.call.name): \($0.content)" }
        return AgentReply(spokenText: settings.spoken(from: text), detailText: ([text] + lines).joined(separator: "\n"), toolCallsUsed: used)
    }
}
