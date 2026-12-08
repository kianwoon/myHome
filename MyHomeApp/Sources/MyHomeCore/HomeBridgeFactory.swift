import Foundation
import NativeBackend

/// Builds the one backend the app talks to: the native Swift bridge.
///
/// The config lives where the Briturn cloud's does (`BriturnCloudMac`): the app's
/// Info.plist, with an environment-named file for runs without a bundle. Under
/// the key `NativeBackend`:
///
///     config           the native bridge's settings (`NativeBridgeConfig`)
///     unavailableText  what every request answers when the config is unusable
///
/// There is no other backend. Anything that stops the native bridge from being
/// built (no section, a missing key, a bad value) is logged as an error and
/// leaves `UnavailableBridge`, which answers every request `{"ok":false,"error":...}`.
public enum HomeBridgeFactory {
    /// Info.plist key holding the dictionary.
    public static let infoDictionaryKey = "NativeBackend"
    /// Dev override for runs without an app bundle (`swift run`, probes): a plist
    /// file whose root is the same dictionary.
    public static let environmentFileKey = "MYHOME_NATIVE_BACKEND"
    /// The native settings inside the dictionary.
    public static let configKey = "config"
    /// The failure text inside the dictionary.
    public static let unavailableTextKey = "unavailableText"
    /// Used only when the dictionary itself is missing, so it cannot carry the text.
    public static let missingSectionText = "MyHome's backend configuration is missing; reinstall the app."

    /// The one bridge the whole app shares (store, settings, quit).
    public static let shared: HomeBridge = make()

    /// The raw dictionary: Info.plist first, then the environment file.
    static func section(bundle: Bundle, environment: [String: String]) -> [String: Any]? {
        if let found = bundle.object(forInfoDictionaryKey: infoDictionaryKey) as? [String: Any] { return found }
        guard let path = environment[environmentFileKey], !path.isEmpty,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    /// The text a failed bridge answers with.
    static func unavailableText(bundle: Bundle, environment: [String: String]) -> String {
        (section(bundle: bundle, environment: environment)?[unavailableTextKey] as? String) ?? missingSectionText
    }

    /// The native settings, when they are present and decode; nil (with the
    /// reason logged as an error) otherwise.
    public static func nativeConfig(bundle: Bundle = .main,
                                    environment: [String: String] = ProcessInfo.processInfo.environment)
        -> NativeBridgeConfig? {
        guard let section = section(bundle: bundle, environment: environment) else {
            AppLog.store.error("MyHome: native backend config section is missing; the backend is unavailable")
            return nil
        }
        guard let raw = section[configKey] as? [String: Any],
              let data = try? PropertyListSerialization.data(fromPropertyList: raw, format: .xml, options: 0) else {
            AppLog.store.error("MyHome: native backend config is missing or not a dictionary; the backend is unavailable")
            return nil
        }
        do {
            let config = try NativeBridgeConfig.decode(plist: data)
            let missing = config.texts.missingKeys
            guard missing.isEmpty else {
                AppLog.store.error("MyHome: native backend config lacks \(missing.count, privacy: .public) texts; the backend is unavailable")
                return nil
            }
            return config
        } catch {
            AppLog.store.error("MyHome: native backend config unusable (\(String(describing: error), privacy: .public)); the backend is unavailable")
            return nil
        }
    }

    /// A new bridge for the current config: the native one, or `UnavailableBridge`.
    public static func make(bundle: Bundle = .main,
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> HomeBridge {
        guard let config = nativeConfig(bundle: bundle, environment: environment) else {
            return UnavailableBridge(text: unavailableText(bundle: bundle, environment: environment))
        }
        return NativeBridgeAdapter(backend: NativeBridge(config: config))
    }
}

/// The failed backend: answers every request with `{"ok": false, "error": text}`
/// so the UI shows the configured message instead of hanging or crashing.
public struct UnavailableBridge: HomeBridge {
    public let text: String

    public init(text: String) {
        self.text = text
    }

    public func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        ["ok": false, "error": text]
    }

    public func stop() {}
}
