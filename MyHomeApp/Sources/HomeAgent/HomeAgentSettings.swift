// Everything tunable about the agent, read from the `agent` dictionary of the
// app's config plist (Config/TuyaCloud.plist, example in
// Config/TuyaCloud.example.plist): the system prompt, step and tool-call
// limits, timeouts, the model-facing tool messages and the optional provider
// presets the user can pick from. Nothing has a default in code: a missing
// key is a typed error, so a prompt, URL, model id or limit never hides in Swift.
import Foundation

public struct HomeAgentSettings: Codable, Equatable, Sendable {
    /// A provider the user can add with one tap; all values are the config's.
    public struct Preset: Codable, Equatable, Sendable {
        public var displayName: String
        public var kind: ModelProvider.Kind
        public var baseURL: String?
        public var modelID: String?

        public init(displayName: String, kind: ModelProvider.Kind, baseURL: String? = nil, modelID: String? = nil) {
            self.displayName = displayName
            self.kind = kind
            self.baseURL = baseURL
            self.modelID = modelID
        }

        /// A provider made from this preset (a fresh id and Keychain account).
        public func makeProvider() -> ModelProvider {
            switch kind {
            case .appleOnDevice: return .appleOnDevice(displayName: displayName)
            case .openAICompatible: return .openAICompatible(displayName: displayName, baseURL: baseURL ?? "", modelID: modelID ?? "")
            }
        }
    }

    public enum LoadError: Error, Equatable {
        case missingConfiguration
        case invalid(String)
    }

    public var systemPrompt: String
    /// Most model turns in one request (also the tool-call rounds).
    public var maxSteps: Int
    /// Most tool calls in one request, on every engine.
    public var maxToolCalls: Int
    public var requestTimeoutSeconds: Double
    /// Longest spoken reply in characters; longer text is cut at a sentence end. 0 = no cap.
    public var spokenMaxCharacters: Int
    /// Optional cap on the reply tokens an OpenAI-compatible provider may generate.
    public var maxTokens: Int?
    public var toolMessages: AgentToolMessages
    public var presets: [Preset]
    /// Optional name of the header that carries the conversation id on every
    /// OpenAI-compatible request (some providers refuse requests without one).
    /// Absent = no header.
    public var conversationHeader: String?

    public init(systemPrompt: String, maxSteps: Int, maxToolCalls: Int, requestTimeoutSeconds: Double, spokenMaxCharacters: Int,
                maxTokens: Int? = nil, toolMessages: AgentToolMessages, presets: [Preset] = [], conversationHeader: String? = nil) {
        self.systemPrompt = systemPrompt
        self.maxSteps = maxSteps
        self.maxToolCalls = maxToolCalls
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.spokenMaxCharacters = spokenMaxCharacters
        self.maxTokens = maxTokens
        self.toolMessages = toolMessages
        self.presets = presets
        self.conversationHeader = conversationHeader
    }

    /// From the decoded plist root (the file's top-level dictionary) and the key of its agent dictionary.
    public init(plistRoot: [String: Any], agentKey: String) throws {
        guard let agent = plistRoot[agentKey] as? [String: Any] else { throw LoadError.missingConfiguration }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: agent, format: .binary, options: 0)
            self = try PropertyListDecoder().decode(HomeAgentSettings.self, from: data)
        } catch {
            throw LoadError.invalid(String(describing: error))
        }
        guard maxSteps > 0, maxToolCalls >= 0, requestTimeoutSeconds > 0 else { throw LoadError.invalid("limits") }
    }

    /// Reads the plist at `url`.
    public init(plistAt url: URL, agentKey: String) throws {
        guard let data = try? Data(contentsOf: url),
              let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            throw LoadError.missingConfiguration
        }
        try self.init(plistRoot: root, agentKey: agentKey)
    }

    /// `text` as spoken: first paragraph, cut at the last sentence end within the cap.
    public func spoken(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let paragraph = trimmed.components(separatedBy: "\n\n").first ?? trimmed
        guard spokenMaxCharacters > 0, paragraph.count > spokenMaxCharacters else { return paragraph }
        let head = String(paragraph.prefix(spokenMaxCharacters))
        if let end = head.lastIndex(where: { ".!?。！？".contains($0) }) { return String(head[...end]) }
        return head
    }
}
