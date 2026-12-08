// Tool calling over plain text, for providers or proxies that do not pass
// native function calls through. The tool list is rendered into the system
// prompt; the model emits one JSON object per line ({"tool":…,"arguments":…});
// results go back as a user message. Both transports use this when native
// tool calls are unavailable, and also to recover tool-call lines a model
// wrote into its text while native mode was on.
import Foundation

// The parsing mechanics live in HomeAgent (TextToolProtocol); the Mac keeps its prompt block here.
public extension TextToolProtocol {
    // allow-hardcode: model prompt text (the text-protocol contract, reviewed guidance).
    /// The prompt block that teaches the protocol and lists the tools.
    public static func render(_ tools: [AgentToolDefinition]) -> String {
        var lines = [
            "TOOLS. You can call the tools below. To call one, write a line that contains ONLY a JSON object of the form",
            "{\"tool\":\"<name>\",\"arguments\":{…}} — one object per line, several lines allowed, nothing else on those lines.",
            "After writing tool calls, STOP and wait: each result comes back in a message starting with \"\(resultLead)\".",
            "When no tool is needed, answer in plain text (no JSON). Never invent tool results.",
            "",
        ]
        for tool in tools {
            lines.append("- \(tool.name): \(tool.description)")
            lines.append("  arguments schema: \(tool.parameters.jsonText)")
        }
        return lines.joined(separator: "\n")
    }
}
