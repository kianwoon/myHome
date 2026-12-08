import Foundation
import NativeBackend

/// Picks the backend the app talks to, from ONE config value.
///
/// The config lives where the Briturn cloud's does (`BriturnCloudMac`): the app's
/// Info.plist, with an environment-named file for runs without a bundle. Under
/// the key `NativeBackend`:
///
///     enabled   Bool, false or absent = the Python bridge (the default)
///     config    the native bridge's settings (`NativeBridgeConfig`)
///
/// Anything that stops the native bridge from being built (no config, a missing
/// key, a bad value) leaves the Python bridge in place and says so in the log.
public enum HomeBridgeFactory {
    /// Info.plist key holding the dictionary.
    public static let infoDictionaryKey = "NativeBackend"
    /// Dev override for runs without an app bundle (`swift run`, probes): a plist
    /// file whose root is the same dictionary.
    public static let environmentFileKey = "MYHOME_NATIVE_BACKEND"
    /// The switch inside the dictionary.
    public static let enabledKey = "enabled"
    /// The native settings inside the dictionary.
    public static let configKey = "config"

    /// The one bridge the whole app shares (store, settings, quit).
    public static let shared: HomeBridge = make()

    /// What the config asks for.
    public enum Selection: Equatable {
        case python
        case native
    }

    /// The raw dictionary: Info.plist first, then the environment file.
    static func section(bundle: Bundle, environment: [String: String]) -> [String: Any]? {
        if let found = bundle.object(forInfoDictionaryKey: infoDictionaryKey) as? [String: Any] { return found }
        guard let path = environment[environmentFileKey], !path.isEmpty,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    /// The selection the config makes; Python when it says nothing.
    public static func selection(bundle: Bundle = .main,
                                 environment: [String: String] = ProcessInfo.processInfo.environment) -> Selection {
        let enabled = section(bundle: bundle, environment: environment)?[enabledKey] as? Bool
        return enabled == true ? .native : .python
    }

    /// The native settings, when the config enables them and they decode.
    public static func nativeConfig(bundle: Bundle = .main,
                                    environment: [String: String] = ProcessInfo.processInfo.environment)
        -> NativeBridgeConfig? {
        guard selection(bundle: bundle, environment: environment) == .native,
              let raw = section(bundle: bundle, environment: environment)?[configKey] as? [String: Any],
              let data = try? PropertyListSerialization.data(fromPropertyList: raw, format: .xml, options: 0) else {
            return nil
        }
        do {
            let config = try NativeBridgeConfig.decode(plist: data)
            let missing = config.texts.missingKeys
            guard missing.isEmpty else {
                AppLog.store.error("MyHome: native backend config lacks \(missing.count, privacy: .public) texts; using the Python bridge")
                return nil
            }
            return config
        } catch {
            AppLog.store.error("MyHome: native backend config unusable (\(String(describing: error), privacy: .public)); using the Python bridge")
            return nil
        }
    }

    /// A new bridge for the current config. Python unless the config enables
    /// the native backend and it decodes.
    public static func make(bundle: Bundle = .main,
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> HomeBridge {
        guard let config = nativeConfig(bundle: bundle, environment: environment) else { return BridgeClient.shared }
        return NativeBridgeAdapter(backend: NativeBridge(config: config))
    }
}
