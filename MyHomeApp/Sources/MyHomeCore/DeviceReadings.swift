// How a cover's open/closed state and a battery level are read, by datapoint CODE and the dp's
// own range, the same rules the iPhone/iPad apply (MyHomeMobile DeviceModel+Power / batteryLevel).
// The codes and thresholds are config: the "home" dictionary of MacTheme.plist, with the same key
// names as the iPhone/iPad's TuyaCloud.plist "home" section. Without that config nothing is read.
import Foundation

public struct DeviceReadingRules: Equatable, Sendable {
    /// Codes that hold a cover's position, first present wins (e.g. reported before target).
    public let positionCodes: [String]
    /// True when the device reports 0 for fully open, so the value is flipped.
    public let positionInverted: Bool
    /// Open percent at or below which a cover counts as closed.
    public let closedAtPercent: Double
    /// Codes that hold a battery level, first present wins.
    public let batteryCodes: [String]
    /// Battery percent at or below which the level is shown as low; nil never marks it low.
    public let batteryLowPercent: Double?

    public static let dictionaryKey = "home"
    private enum Key {
        static let positionCodes = "positionCodes"
        static let positionInverted = "positionInverted"
        static let closedAtPercent = "closedAtPercent"
        static let batteryCodes = "batteryCodes"
        static let batteryLowPercent = "batteryLowPercent"
    }

    public init(positionCodes: [String], positionInverted: Bool, closedAtPercent: Double,
                batteryCodes: [String], batteryLowPercent: Double?) {
        self.positionCodes = positionCodes
        self.positionInverted = positionInverted
        self.closedAtPercent = closedAtPercent
        self.batteryCodes = batteryCodes
        self.batteryLowPercent = batteryLowPercent
    }

    /// Parses the "home" dictionary; nil when the position rules are incomplete.
    public init?(dictionary: [String: Any]) {
        guard let codes = dictionary[Key.positionCodes] as? [String], !codes.isEmpty,
              let closedAt = (dictionary[Key.closedAtPercent] as? NSNumber)?.doubleValue else { return nil }
        self.init(positionCodes: codes,
                  positionInverted: (dictionary[Key.positionInverted] as? Bool) ?? false,
                  closedAtPercent: closedAt,
                  batteryCodes: dictionary[Key.batteryCodes] as? [String] ?? [],
                  batteryLowPercent: (dictionary[Key.batteryLowPercent] as? NSNumber)?.doubleValue)
    }

    /// Parses a whole MacTheme plist's "home" dictionary.
    public init?(plist data: Data) {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let home = root[Self.dictionaryKey] as? [String: Any] else { return nil }
        self.init(dictionary: home)
    }
}

/// Which dps are actions (a momentary button per option, one send, never shown as selected) and
/// which dp shows their live status: the optional "actionCodes" of the same "home" dictionary,
/// action dp code -> status dp code ("" = no status). Absent = no actions.
public struct ActionDatapointRules: Equatable, Sendable {
    public let statusCodeByAction: [String: String]

    private static let key = "actionCodes"

    public init(statusCodeByAction: [String: String] = [:]) {
        self.statusCodeByAction = statusCodeByAction
    }

    /// Parses the "home" dictionary; entries with an empty action code are dropped.
    public init(dictionary: [String: Any]) {
        let given = dictionary[Self.key] as? [String: String] ?? [:]
        self.init(statusCodeByAction: given.filter { !$0.key.isEmpty })
    }

    /// Parses a whole MacTheme plist's "home" dictionary; empty rules when it is missing.
    public init(plist data: Data) {
        let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        self.init(dictionary: root?[DeviceReadingRules.dictionaryKey] as? [String: Any] ?? [:])
    }

    public func isAction(code: String) -> Bool { statusCodeByAction[code] != nil }

    /// The status dp code shown with an action; nil when it has none.
    public func statusCode(forAction code: String) -> String? {
        statusCodeByAction[code].flatMap { $0.isEmpty ? nil : $0 }
    }
}

extension MacTheme {
    /// The action rules bundled with the app; empty when MacTheme.plist is missing or has none.
    public static let actionRules: ActionDatapointRules = {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: resourceExtension),
              let data = try? Data(contentsOf: url) else { return ActionDatapointRules() }
        return ActionDatapointRules(plist: data)
    }()

    /// The reading rules bundled with the app; nil when MacTheme.plist or its "home" dictionary is missing.
    public static let readingRules: DeviceReadingRules? = {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: resourceExtension),
              let data = try? Data(contentsOf: url) else { return nil }
        return DeviceReadingRules(plist: data)
    }()
}

extension DeviceState {
    /// The dp id for a schema code: from the spec's capabilities, else the bridge's code map.
    public func dpId(forCode code: String) -> String? {
        capabilities.first { $0.code == code }?.dpId ?? codes[code]
    }

    /// The value of `code` as a percent of its dp's own range (0...100); nil without a reading.
    /// A dp with no usable range is taken as already in percent.
    public func percent(ofCode code: String) -> Double? {
        guard let id = dpId(forCode: code), let raw = dps[id]?.doubleValue else { return nil }
        let capability = capabilities.first { $0.dpId == id }
        if let low = capability?.minValue, let high = capability?.maxValue, high > low {
            return min(max((raw - low) / (high - low) * 100, 0), 100)
        }
        return min(max(raw, 0), 100)
    }

    /// How open a cover is (0 closed ... 100 fully open), after the inversion rule.
    public func openPercent(_ rules: DeviceReadingRules) -> Double? {
        for code in rules.positionCodes {
            if let value = percent(ofCode: code) { return rules.positionInverted ? 100 - value : value }
        }
        return nil
    }

    /// Open when above `closedAtPercent`; nil when the position is unknown.
    public func isOpen(_ rules: DeviceReadingRules) -> Bool? {
        openPercent(rules).map { $0 > rules.closedAtPercent }
    }

    /// Battery level as a percent of full; nil when the device has no battery code or reading.
    public func batteryLevel(_ rules: DeviceReadingRules) -> Double? {
        for code in rules.batteryCodes {
            if let value = percent(ofCode: code) { return value }
        }
        return nil
    }
}
