// Re-exported so the Mac app's views reach the shared wording (ReachText) through MyHomeCore, as they
// reach BriturnCloud (BriturnCloudMac.swift).
@_exported import HomeReach
import Foundation

/// The Mac's reach settings: the shared thresholds (`ReachSettings`) plus the two knobs only the Mac
/// needs for reading a cloud write back. Every value comes from the `reach` dictionary beside the
/// native backend's `config` in Info.plist (see `HomeBridgeFactory`); nothing here has a default, so
/// a missing key means "no reach settings", never a silent literal.
public struct ReachConfig: Equatable, Sendable {
    public let settings: ReachSettings
    /// After a cloud publish is accepted, the wait before each read-back of the device's status.
    public let confirmReadDelaySeconds: Double
    /// How many read-backs to try (inside `settings.tapBudgetSeconds`) before the tap ends as sent, not confirmed.
    public let confirmReadAttempts: Int

    public init(settings: ReachSettings, confirmReadDelaySeconds: Double, confirmReadAttempts: Int) {
        self.settings = settings
        self.confirmReadDelaySeconds = confirmReadDelaySeconds
        self.confirmReadAttempts = confirmReadAttempts
    }

    private struct MacKeys: Decodable {
        let confirmReadDelaySeconds: Double
        let confirmReadAttempts: Int
    }

    /// Decodes the `reach` dictionary; throws when a key is missing or a value is not usable.
    public static func decode(_ dictionary: [String: Any]) throws -> ReachConfig {
        let data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
        let decoder = PropertyListDecoder()
        let settings = try decoder.decode(ReachSettings.self, from: data)
        let mac = try decoder.decode(MacKeys.self, from: data)
        guard mac.confirmReadDelaySeconds >= 0, mac.confirmReadDelaySeconds.isFinite, mac.confirmReadAttempts >= 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "confirmRead settings must not be negative"))
        }
        return ReachConfig(settings: settings, confirmReadDelaySeconds: mac.confirmReadDelaySeconds,
                           confirmReadAttempts: mac.confirmReadAttempts)
    }
}

extension HomeBridgeFactory {
    /// The `reach` settings inside the backend dictionary.
    public static let reachKey = "reach"

    /// The reach settings, when present and valid; nil (with the reason logged as an error) otherwise.
    /// Without them the app never shows a Tuya device's power as known, so nothing can be toggled blind.
    public static func reachConfig(bundle: Bundle = .main,
                                   environment: [String: String] = ProcessInfo.processInfo.environment) -> ReachConfig? {
        guard let raw = section(bundle: bundle, environment: environment)?[reachKey] as? [String: Any] else {
            AppLog.store.error("MyHome: reach settings are missing; Tuya power will show as unknown")
            return nil
        }
        do {
            return try ReachConfig.decode(raw)
        } catch {
            AppLog.store.error("MyHome: reach settings unusable (\(String(describing: error), privacy: .public)); Tuya power will show as unknown")
            return nil
        }
    }
}
