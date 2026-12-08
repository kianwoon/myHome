// What the host app gives the agent: tools. HomeAgent knows nothing about
// Tuya, Briturn or any device; a tool is a name, a description, a JSON-schema
// for its arguments and an async `run`. Every call, whichever engine makes it
// (the transport loop or the Apple on-device session), goes through one
// AgentToolExecutor so lookup, the call budget and the call log are the same.
import Foundation

public protocol AgentTool: Sendable {
    var name: String { get }
    /// What the tool does, as the model reads it.
    var description: String { get }
    /// JSON schema of the arguments (an object schema).
    var parameters: JSONValue { get }
    /// Runs the tool; the returned text goes back to the model. A thrown
    /// error is reported to the model as a failed call, not to the user.
    func run(arguments: [String: JSONValue]) async throws -> String
}

public extension AgentTool {
    var definition: AgentToolDefinition { AgentToolDefinition(name: name, description: description, parameters: parameters) }
}

/// Model-facing wording the executor needs. The host supplies it (config),
/// so no prompt text lives in code.
public struct AgentToolMessages: Codable, Equatable, Sendable {
    /// Result for a call made after the budget is spent.
    public var budgetReached: String
    /// Result for a call to a tool that does not exist; the tool name is appended.
    public var unknownTool: String
    /// Prefix of a failed call's result.
    public var errorPrefix: String

    public init(budgetReached: String, unknownTool: String, errorPrefix: String) {
        self.budgetReached = budgetReached
        self.unknownTool = unknownTool
        self.errorPrefix = errorPrefix
    }
}

/// Runs the tool calls of one agent turn: lookup, budget, counting, log.
public actor AgentToolExecutor {
    /// One executed (or refused) call and what the model was told.
    public struct Record: Equatable, Sendable {
        public let call: AgentToolCall
        public let content: String
        public let failed: Bool
    }

    private let tools: [String: AgentTool]
    private let maxToolCalls: Int
    private let messages: AgentToolMessages
    public private(set) var records: [Record] = []
    /// Calls that actually ran (refused ones do not count).
    public private(set) var callsUsed = 0

    public init(tools: [AgentTool], maxToolCalls: Int, messages: AgentToolMessages) {
        self.tools = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        self.maxToolCalls = maxToolCalls
        self.messages = messages
    }

    public func execute(_ call: AgentToolCall) async -> Record {
        let record: Record
        if let tool = tools[call.name] {
            if callsUsed >= maxToolCalls {
                record = Record(call: call, content: messages.errorPrefix + messages.budgetReached, failed: true)
            } else {
                callsUsed += 1
                do {
                    record = Record(call: call, content: try await tool.run(arguments: call.arguments), failed: false)
                } catch {
                    record = Record(call: call, content: messages.errorPrefix + error.localizedDescription, failed: true)
                }
            }
        } else {
            record = Record(call: call, content: messages.errorPrefix + messages.unknownTool + " " + call.name, failed: true)
        }
        records.append(record)
        return record
    }
}
