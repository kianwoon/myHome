import Foundation
@testable import HomeAgent

/// Scripted model: each `complete` answers with the next queued turn and records what it was sent.
@MainActor
final class ScriptedTransport: AgentTransport {
    var turns: [AgentTurn]
    var seen: [[AgentMessage]] = []
    var seenTools: [[AgentToolDefinition]] = []
    var unavailableReason: String?
    var toolWire: AgentToolWire { .native }
    var requestTimeout: TimeInterval = 0

    init(_ turns: [AgentTurn]) { self.turns = turns }

    func complete(_ messages: [AgentMessage], tools: [AgentToolDefinition]) async throws -> AgentTurn {
        seen.append(messages)
        seenTools.append(tools)
        return turns.isEmpty ? AgentTurn(text: "done") : turns.removeFirst()
    }
}

/// A tool whose result and call log the test controls.
final class RecordingTool: AgentTool, @unchecked Sendable {
    let name: String
    let description = "test tool"
    let parameters: JSONValue = .object(["type": .string("object"), "properties": .object([:])])
    private let outcome: Result<String, Error>
    private let lock = NSLock()
    private var received: [[String: JSONValue]] = []

    init(name: String, outcome: Result<String, Error>) {
        self.name = name
        self.outcome = outcome
    }

    var calls: [[String: JSONValue]] { lock.lock(); defer { lock.unlock() }; return received }

    func run(arguments: [String: JSONValue]) async throws -> String {
        lock.lock(); received.append(arguments); lock.unlock()
        return try outcome.get()
    }
}

struct ToolBoom: Error, LocalizedError { var errorDescription: String? { "boom" } }

enum Fixtures {
    static let messages = AgentToolMessages(budgetReached: "budget spent", unknownTool: "no such tool", errorPrefix: "ERR: ")

    static func settings(maxSteps: Int = 4, maxToolCalls: Int = 8, spokenMax: Int = 0) -> HomeAgentSettings {
        HomeAgentSettings(systemPrompt: "system prompt", maxSteps: maxSteps, maxToolCalls: maxToolCalls, requestTimeoutSeconds: 9,
                          spokenMaxCharacters: spokenMax, toolMessages: messages)
    }
}

/// In-memory key store.
final class MemoryKeyStore: AgentKeyStore {
    var keys: [String: String] = [:]
    func key(account: String) -> String? { keys[account] }
    func save(_ key: String, account: String) -> Bool { keys[account] = key; return true }
    func delete(account: String) { keys[account] = nil }
}
