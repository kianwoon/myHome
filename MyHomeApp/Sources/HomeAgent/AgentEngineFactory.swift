// Picks the engine for the selected provider: Apple on-device (typed
// `modelUnavailable` when it cannot run) or an OpenAI-compatible transport
// loop built from the user's provider entry and the Keychain.
import Foundation

public enum AgentEngineFactory {
    @MainActor
    /// `conversationID` is the caller's conversation (nil = a new one for this engine).
    public static func makeEngine(for provider: ModelProvider, settings: HomeAgentSettings, keys: AgentKeyStore,
                                  session: URLSession, conversationID: String? = nil) throws -> AgentEngine {
        switch provider.kind {
        case .appleOnDevice:
            if let reason = AppleOnDeviceAvailability.check() { throw HomeAgentError.modelUnavailable(reason) }
            #if canImport(FoundationModels)
            if #available(iOS 26, macOS 26, *) { return AppleOnDeviceEngine() }
            #endif
            throw HomeAgentError.modelUnavailable(.frameworkMissing)
        case .openAICompatible:
            let transport = OpenAICompatibleTransport(provider: provider, keys: keys, session: session,
                                                      requestTimeout: settings.requestTimeoutSeconds, maxTokens: settings.maxTokens,
                                                      conversationHeader: settings.conversationHeader, conversationID: conversationID)
            if let failure = transport.unavailableFailure { throw failure }
            return TransportLoopEngine(transport: transport)
        }
    }

    /// A runner for the config's selected provider.
    @MainActor
    public static func makeRunner(config: ModelProviderConfig, settings: HomeAgentSettings, tools: [AgentTool],
                                  keys: AgentKeyStore, session: URLSession, conversationID: String? = nil) throws -> HomeAgentRunner {
        let engine = try makeEngine(for: config.selected, settings: settings, keys: keys, session: session, conversationID: conversationID)
        return HomeAgentRunner(engine: engine, settings: settings, tools: tools)
    }
}
