// Which language model the agent talks to. A Codable list of providers the
// user can edit at runtime plus the selected one; the default is Apple
// on-device. Everything here is user data: base URLs and model ids are typed
// in Settings (or come from the config plist presets), never from code. The
// API key is NOT part of this data: a provider only names the Keychain
// account (`keychainAccount`) its key is stored under.
import Foundation

public struct ModelProvider: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case appleOnDevice
        case openAICompatible
    }

    /// Stable id of the built-in Apple on-device entry.
    public static let appleOnDeviceID = "apple-on-device"

    public var id: String
    public var displayName: String
    public var kind: Kind
    /// Base of the chat-completions API (the path after it is the protocol's); nil for Apple on-device.
    public var baseURL: String?
    public var modelID: String?
    /// Keychain account holding this provider's API key (never the key itself).
    public var keychainAccount: String?
    /// The base URL the user agreed to send their requests and home data to; nil until they do.
    /// Tied to the URL, so pointing the provider somewhere else asks again. Older saved data
    /// has no such field and decodes as nil (not agreed).
    public var sharingConsentURL: String?

    public init(id: String, displayName: String, kind: Kind, baseURL: String? = nil, modelID: String? = nil,
                keychainAccount: String? = nil, sharingConsentURL: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.kind = kind
        self.baseURL = baseURL
        self.modelID = modelID
        self.keychainAccount = keychainAccount
        self.sharingConsentURL = sharingConsentURL
    }

    /// True when this provider runs off the device and the user has not agreed to share with
    /// its current base URL. Apple on-device never needs it.
    public var needsSharingConsent: Bool {
        guard kind == .openAICompatible else { return false }
        guard let agreed = sharingConsentURL, let current = resolvedBaseURL?.absoluteString else { return true }
        return agreed != current
    }

    /// Records the user's agreement for the current base URL.
    public mutating func grantSharingConsent() { sharingConsentURL = resolvedBaseURL?.absoluteString }

    public mutating func revokeSharingConsent() { sharingConsentURL = nil }

    public static func appleOnDevice(displayName: String) -> ModelProvider {
        ModelProvider(id: appleOnDeviceID, displayName: displayName, kind: .appleOnDevice)
    }

    /// A new OpenAI-compatible provider; its Keychain account is its (unique) id.
    public static func openAICompatible(displayName: String, baseURL: String, modelID: String) -> ModelProvider {
        let id = UUID().uuidString
        return ModelProvider(id: id, displayName: displayName, kind: .openAICompatible, baseURL: baseURL, modelID: modelID, keychainAccount: id)
    }

    /// Why this provider cannot be used as configured (before any key check); nil when complete.
    public var configurationProblem: ProviderFailure? {
        guard kind == .openAICompatible else { return nil }
        guard let url = resolvedBaseURL, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host?.isEmpty == false else {
            return .invalidBaseURL
        }
        guard let model = modelID?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else { return .noModel }
        return nil
    }

    /// `baseURL` parsed, without trailing slashes.
    public var resolvedBaseURL: URL? {
        guard var text = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        while text.hasSuffix("/") { text.removeLast() }
        return URL(string: text)
    }
}

public struct ModelProviderConfig: Codable, Equatable, Sendable {
    public var providers: [ModelProvider]
    public var selectedID: String

    public init(providers: [ModelProvider], selectedID: String) {
        self.providers = providers
        self.selectedID = selectedID
    }

    /// The default: only Apple on-device, selected.
    public static func initial(appleDisplayName: String) -> ModelProviderConfig {
        ModelProviderConfig(providers: [.appleOnDevice(displayName: appleDisplayName)], selectedID: ModelProvider.appleOnDeviceID)
    }

    /// The selected provider; Apple on-device when the id is stale (provider removed).
    public var selected: ModelProvider {
        providers.first { $0.id == selectedID } ?? providers.first { $0.kind == .appleOnDevice }
            ?? .appleOnDevice(displayName: "")
    }

    public mutating func add(_ provider: ModelProvider, select: Bool = false) {
        if let index = providers.firstIndex(where: { $0.id == provider.id }) { providers[index] = provider } else { providers.append(provider) }
        if select { selectedID = provider.id }
    }

    /// Removes a provider (Apple on-device cannot be removed); selection falls back to Apple.
    public mutating func remove(id: String) {
        guard id != ModelProvider.appleOnDeviceID else { return }
        providers.removeAll { $0.id == id }
        if selectedID == id { selectedID = ModelProvider.appleOnDeviceID }
    }

    // MARK: - Persistence (the caller names the defaults key)

    public static func load(defaults: UserDefaults, key: String, appleDisplayName: String) -> ModelProviderConfig {
        guard let data = defaults.data(forKey: key), let config = try? JSONDecoder().decode(ModelProviderConfig.self, from: data) else {
            return .initial(appleDisplayName: appleDisplayName)
        }
        return config
    }

    public func save(to defaults: UserDefaults, key: String) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: key) }
    }
}
