import Foundation

/// Names of the reply texts and hints the Swift callers show or match on.
/// The words live in the host's config (`BridgeTexts`), not in source; the
/// Python bridge's own words (bridge.py) are what the config carries, so a
/// caller reads the same text from either backend.
public enum BridgeTextKey: String, CaseIterable, Sendable {
    // Dispatch and device ids.
    case unknownCommand, unknownDevice, missingDeviceId, noKnownIP, badDeviceId, requestFailed
    // status / set.
    case dpsRequired, statusFailed, setFailed
    // rename / setroom / list.
    case missingName, nameLength, missingRoom, roomEmptyRejected, roomLength, devicesWriteFailed
    case cloudRenameFailed
    case cloudRoomRequired, cloudRoomUnknown, cloudRoomFailed
    // Cloud and account.
    case signinRequired, appAPINotConfigured, badResponse, cloudStatusFailed, specFetchFailed
    case syncEmpty, cloudRequestFailed, appAPIUnavailable
    // Sign-in and config.
    case emailNotConfigured, stepInvalid, codeRequired, sessionWriteFailed
    case fieldMustBeString, fieldRequired, countryDigits, credentialsWriteFailed
    // Tuya IoT Core: no usable credentials, the setconfig test, and a set with no cloud code.
    case iotNotConfigured, iotKeysRequired, authFailed, cloudTestFailed, noCloudCode
    // Rescan / scan.
    case scanFailed
    // Briturn.
    case briturnUnknown, briturnNothingToSet, briturnBrightness, briturnCctNumbers
    case briturnGroupType, briturnGroupRequired, briturnTimersList, briturnTimersRequired
    // Schedules.
    case scheduleRequestFailed, daysInvalid, timeInvalid, badName, missingCategory, missingGroupId
    case scheduleNotFound, nothingToEdit, onInvalid, noInstructions, editNotApplied, enableInvalid
    case toggleNotApplied, badDP, dpLogFailed
    // Local exchange without a usable local path.
    case noLocalVersion
}

/// The configured wording for every `BridgeTextKey`. Decodes from, and encodes
/// to, a flat string dictionary keyed by the case names.
public struct BridgeTexts: Sendable, Codable, Equatable {
    public var values: [String: String]

    public init(values: [String: String]) {
        self.values = values
    }

    public init(from decoder: Decoder) throws {
        values = try decoder.singleValueContainer().decode([String: String].self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(values)
    }

    /// The text for a key; the key name itself when the config lacks it, so a
    /// gap is visible rather than blank.
    public func callAsFunction(_ key: BridgeTextKey) -> String {
        values[key.rawValue] ?? key.rawValue
    }

    /// A text with `%d` / `%@` slots filled.
    public func format(_ key: BridgeTextKey, _ arguments: CVarArg...) -> String {
        String(format: self(key), arguments: arguments)
    }

    /// Keys the config does not define.
    public var missingKeys: [String] {
        BridgeTextKey.allCases.map(\.rawValue).filter { values[$0] == nil }
    }
}
