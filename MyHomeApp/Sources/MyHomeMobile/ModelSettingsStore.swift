import Foundation
import HomeAgent

/// The user's model providers: the list and selection (UserDefaults, under the
/// config's key) and each provider's API key (Keychain, under the config's
/// service). Apple on-device is built in; everything else is typed in or
/// prefilled from the plist presets.
@MainActor
final class ModelSettingsStore: ObservableObject {
    @Published private(set) var config: ModelProviderConfig
    let presets: [HomeAgentSettings.Preset]
    let keys: AgentKeyStore
    private let defaults: UserDefaults
    private let defaultsKey: String

    init(voice: VoiceConfig, presets: [HomeAgentSettings.Preset], defaults: UserDefaults = .standard,
         keys: AgentKeyStore? = nil) {
        self.presets = presets
        self.defaults = defaults
        self.defaultsKey = voice.providersDefaultsKey
        self.keys = keys ?? KeychainKeyStore(service: voice.keychainService)
        self.config = ModelProviderConfig.load(defaults: defaults, key: voice.providersDefaultsKey,
                                               appleDisplayName: String(localized: "model.apple.name"))
    }

    var providers: [ModelProvider] { config.providers }
    var selectedID: String { config.selectedID }

    /// Why Apple on-device cannot run right now; nil when it can.
    var appleUnavailable: ModelUnavailableReason? { AppleOnDeviceAvailability.check() }

    func hasKey(_ provider: ModelProvider) -> Bool {
        guard let account = provider.keychainAccount else { return false }
        return keys.key(account: account)?.isEmpty == false
    }

    func select(_ id: String) {
        config.selectedID = id
        persist()
    }

    /// Adds or updates a provider. A blank `apiKey` keeps the stored key.
    /// Returns false when the key could not be stored in the Keychain.
    @discardableResult
    func save(_ provider: ModelProvider, apiKey: String, select: Bool) -> Bool {
        let key = apiKey.trimmed
        if !key.isEmpty, let account = provider.keychainAccount, !keys.save(key, account: account) { return false }
        config.add(provider, select: select)
        persist()
        return true
    }

    func delete(_ provider: ModelProvider) {
        if let account = provider.keychainAccount { keys.delete(account: account) }
        config.remove(id: provider.id)
        persist()
    }

    private func persist() {
        config.save(to: defaults, key: defaultsKey)
    }
}
