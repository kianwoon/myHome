// An engine turns one utterance into the model's final text, calling tools
// through the shared AgentToolExecutor on the way. Two engines exist because
// the two model families differ in who drives the tool loop:
//  - TransportLoopEngine: WE drive it, one `AgentTransport.complete` per model
//    turn (OpenAI-compatible providers, or a scripted transport in tests).
//  - AppleOnDeviceEngine: FoundationModels drives it inside a session that is
//    handed the tools; the executor still does lookup, budget and counting.
import Foundation

public struct AgentLimits: Equatable, Sendable {
    public var maxSteps: Int
    public var requestTimeout: TimeInterval

    public init(maxSteps: Int, requestTimeout: TimeInterval) {
        self.maxSteps = maxSteps
        self.requestTimeout = requestTimeout
    }
}

@MainActor
public protocol AgentEngine: AnyObject {
    /// The model's final text for `utterance`, given the earlier exchanges in `history`
    /// (user and plain assistant messages, oldest first). Tool calls go through `executor`.
    func respond(to utterance: String, history: [AgentMessage], systemPrompt: String, tools: [AgentTool],
                 executor: AgentToolExecutor, limits: AgentLimits) async throws -> String
}

/// The loop: model turn → tool calls (executed) → results back → … until the model answers in text.
@MainActor
public final class TransportLoopEngine: AgentEngine {
    public let transport: AgentTransport

    public init(transport: AgentTransport) {
        self.transport = transport
    }

    public func respond(to utterance: String, history: [AgentMessage], systemPrompt: String, tools: [AgentTool],
                        executor: AgentToolExecutor, limits: AgentLimits) async throws -> String {
        if let reason = transport.unavailableReason { throw AgentTransportError.unavailable(reason) }
        let definitions = tools.map(\.definition)
        var messages: [AgentMessage] = [.system(systemPrompt)] + history + [.user(utterance)]
        for _ in 0..<max(limits.maxSteps, 1) {
            if Task.isCancelled { throw HomeAgentError.cancelled }
            transport.requestTimeout = limits.requestTimeout
            let turn = try await transport.complete(messages, tools: definitions)
            if turn.toolCalls.isEmpty {
                let text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw HomeAgentError.emptyReply }
                return text
            }
            messages.append(.assistant(text: turn.text, toolCalls: turn.toolCalls, reasoning: turn.reasoning))
            for call in turn.toolCalls {
                let record = await executor.execute(call)
                messages.append(.tool(callID: call.id, name: call.name, content: record.content))
            }
        }
        throw HomeAgentError.stepsExhausted(limit: limits.maxSteps)
    }
}
