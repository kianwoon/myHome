// The pure mapping between provider-neutral agent types and the OpenAI
// chat-completions wire shapes (request body, reply). No networking, no
// settings: both the Mac's transport and HomeAgent's own use it. Native
// function calling (`tools` / `tool_calls` / role "tool") is the default; the
// text protocol is used when the host passes a prompt renderer for it.
import Foundation

public enum OpenAIChatMapping {
    /// Renders the system-prompt block that teaches the text tool protocol.
    public typealias TextPromptRenderer = ([AgentToolDefinition]) -> String

    /// Why a reply carried no usable text. The host words the user message.
    public enum ReplyError: Error, Equatable {
        case emptyReply
        case outOfTokens
    }

    static let truncationReasons: Set<String> = ["length", "max_tokens"]
    static let thinkOpen = "<think>"
    static let thinkClose = "</think>"

    // MARK: - Request

    /// `maxTokens` nil leaves the limit to the provider.
    public static func body(messages: [AgentMessage], tools: [AgentToolDefinition], wire: AgentToolWire, model: String,
                            maxTokens: Int?, textPrompt: TextPromptRenderer?) -> [String: Any] {
        var body: [String: Any] = ["model": model, "messages": wireMessages(messages, tools: tools, wire: wire, textPrompt: textPrompt)]
        if let maxTokens { body["max_completion_tokens"] = maxTokens }
        if wire == .native, !tools.isEmpty {
            body["tools"] = tools.map { tool -> [String: Any] in
                ["type": "function", "function": ["name": tool.name, "description": tool.description, "parameters": tool.parameters.any]]
            }
            body["tool_choice"] = "auto"
        }
        return body
    }

    /// Provider-neutral messages → chat-completions messages. Tool calls that
    /// travelled as text (ids with the text prefix) stay text in history, so a
    /// native provider is never shown a tool_call_id it did not issue.
    public static func wireMessages(_ messages: [AgentMessage], tools: [AgentToolDefinition], wire: AgentToolWire,
                                    textPrompt: TextPromptRenderer?) -> [[String: Any]] {
        var out: [[String: Any]] = []
        var pendingResults: [String] = []
        func flushResults() {
            guard !pendingResults.isEmpty else { return }
            out.append(["role": "user", "content": pendingResults.joined(separator: "\n\n")])
            pendingResults = []
        }
        for message in messages {
            switch message {
            case .system(let text):
                flushResults()
                var content = text
                if wire == .text, !tools.isEmpty, let textPrompt { content = text + "\n\n" + textPrompt(tools) }
                out.append(["role": "system", "content": content])
            case .user(let text):
                flushResults()
                out.append(["role": "user", "content": text])
            case .assistant(let text, let calls, let reasoning):
                flushResults()
                let native = wire == .native ? calls.filter { !$0.id.hasPrefix(TextToolProtocol.callIDPrefix) } : []
                let textual = calls.filter { !native.contains($0) }
                var content = text
                if !textual.isEmpty {
                    content = ([text] + textual.map(TextToolProtocol.line(for:))).filter { !$0.isEmpty }.joined(separator: "\n")
                }
                var entry: [String: Any] = ["role": "assistant", "content": content]
                if !native.isEmpty {
                    entry["tool_calls"] = native.map { call -> [String: Any] in
                        ["id": call.id, "type": "function",
                         "function": ["name": call.name, "arguments": JSONValue.object(call.arguments).jsonText]]
                    }
                }
                if let reasoning, !reasoning.isEmpty, wire == .native { entry["reasoning_content"] = reasoning }
                out.append(entry)
            case .tool(let callID, let name, let content):
                if wire == .native, !callID.hasPrefix(TextToolProtocol.callIDPrefix) {
                    flushResults()
                    out.append(["role": "tool", "tool_call_id": callID, "content": content])
                } else {
                    pendingResults.append(TextToolProtocol.resultText(name: name, callID: callID, content: content))
                }
            }
        }
        flushResults()
        return out
    }

    // MARK: - Reply

    /// Throws `ReplyError` when the reply has neither text nor tool calls.
    public static func turn(from root: [String: Any], wire: AgentToolWire) throws -> AgentTurn {
        let choice = (root["choices"] as? [[String: Any]])?.first
        let message = choice?["message"] as? [String: Any]
        let finish = choice?["finish_reason"] as? String
        let raw = contentText(message?["content"]).nonEmptyText ?? contentText(choice?["text"])
        var text = stripThinking(raw)
        let reasoning = (message?["reasoning_content"] as? String) ?? (message?["reasoning"] as? String)
        var calls = nativeCalls(message?["tool_calls"])
        var usedWire = wire
        if calls.isEmpty, !text.isEmpty {
            // Tool-call lines in the text: the text protocol, whichever mode was asked for.
            let parsed = TextToolProtocol.parse(text)
            if !parsed.calls.isEmpty {
                calls = parsed.calls
                text = parsed.remainder
                usedWire = .text
            }
        } else if !calls.isEmpty {
            usedWire = .native
        }
        if calls.isEmpty, text.isEmpty {
            if let finish, truncationReasons.contains(finish) { throw ReplyError.outOfTokens }
            throw ReplyError.emptyReply
        }
        return AgentTurn(text: text, toolCalls: calls, reasoning: reasoning, finishReason: finish, usage: usage(from: root), wire: usedWire)
    }

    public static func nativeCalls(_ value: Any?) -> [AgentToolCall] {
        guard let items = value as? [[String: Any]] else { return [] }
        return items.enumerated().compactMap { index, item in
            let function = item["function"] as? [String: Any] ?? item
            guard let name = function["name"] as? String, !name.isEmpty else { return nil }
            let id = (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "call-\(index + 1)"
            var arguments: [String: JSONValue] = [:]
            if let text = function["arguments"] as? String {
                arguments = JSONValue.parse(text)?.objectValue ?? [:]
            } else if let object = function["arguments"] as? [String: Any] {
                arguments = JSONValue(any: object).objectValue ?? [:]
            }
            return AgentToolCall(id: id, name: name, arguments: arguments)
        }
    }

    /// Token usage from either provider family.
    public static func usage(from root: [String: Any]) -> AgentUsage? {
        guard let usage = root["usage"] as? [String: Any] else { return nil }
        let prompt = (usage["prompt_tokens"] ?? usage["input_tokens"]) as? Int
        let completion = (usage["completion_tokens"] ?? usage["output_tokens"]) as? Int
        return AgentUsage(promptTokens: prompt, completionTokens: completion)
    }

    /// `content` as a string, or an array of parts / {type:"text",text} objects joined.
    public static func contentText(_ content: Any?) -> String {
        if let string = content as? String { return string }
        guard let parts = content as? [Any] else { return "" }
        return parts.compactMap { part -> String? in
            if let string = part as? String { return string }
            guard let object = part as? [String: Any] else { return nil }
            let type = object["type"] as? String
            return (type == nil || type == "text" || type == "output_text") ? object["text"] as? String : nil
        }.joined()
    }

    /// Drops hidden-reasoning `<think>…</think>` blocks (an unclosed one hides everything after it).
    public static func stripThinking(_ text: String) -> String {
        var rest = text
        while let open = rest.range(of: thinkOpen) {
            if let close = rest.range(of: thinkClose, range: open.upperBound..<rest.endIndex) {
                rest.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                rest.removeSubrange(open.lowerBound..<rest.endIndex)
            }
        }
        // A stray closer (the opener was cut by the provider): keep what follows it.
        if let close = rest.range(of: thinkClose, options: .backwards) { rest = String(rest[close.upperBound...]) }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension String {
    public var nonEmptyText: String? { isEmpty ? nil : self }
}
