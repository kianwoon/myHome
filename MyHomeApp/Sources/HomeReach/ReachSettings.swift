import Foundation

/// The thresholds of the reach model. Every value comes from configuration: there are no
/// defaults here, a missing key fails decoding, and a value that is not a positive finite
/// number is rejected (so a zero or NaN can never turn a hold off silently).
public struct ReachSettings: Codable, Equatable, Sendable {
    /// A device heard over Bluetooth stays "nearby" this long after its last advert.
    public let nearbyHoldSeconds: Double
    /// A value read over Bluetooth counts as live this long after the read.
    public let bluetoothValueFreshSeconds: Double
    /// A cloud-offline device whose last report is older than this many days has "gone quiet".
    public let quietAfterDays: Double
    /// How long one tap shows "Trying…" before it must end in one of the three outcomes.
    public let tapBudgetSeconds: Double
    /// An answer on home Wi-Fi (LAN) counts as current, and a LAN read as live, this long.
    public let lanFreshSeconds: Double

    /// The key of a setting that is not a positive finite number.
    public struct Invalid: Error, Equatable, Sendable {
        public let key: String
    }

    public init(nearbyHoldSeconds: Double, bluetoothValueFreshSeconds: Double, quietAfterDays: Double,
                tapBudgetSeconds: Double, lanFreshSeconds: Double) throws {
        self.nearbyHoldSeconds = nearbyHoldSeconds
        self.bluetoothValueFreshSeconds = bluetoothValueFreshSeconds
        self.quietAfterDays = quietAfterDays
        self.tapBudgetSeconds = tapBudgetSeconds
        self.lanFreshSeconds = lanFreshSeconds
        try validate()
    }

    private enum CodingKeys: String, CodingKey {
        case nearbyHoldSeconds, bluetoothValueFreshSeconds, quietAfterDays, tapBudgetSeconds, lanFreshSeconds
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        nearbyHoldSeconds = try values.decode(Double.self, forKey: .nearbyHoldSeconds)
        bluetoothValueFreshSeconds = try values.decode(Double.self, forKey: .bluetoothValueFreshSeconds)
        quietAfterDays = try values.decode(Double.self, forKey: .quietAfterDays)
        tapBudgetSeconds = try values.decode(Double.self, forKey: .tapBudgetSeconds)
        lanFreshSeconds = try values.decode(Double.self, forKey: .lanFreshSeconds)
        do { try validate() } catch let invalid as Invalid {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath + [CodingKeys(stringValue: invalid.key)!],
                                                    debugDescription: "\(invalid.key) must be a positive finite number"))
        }
    }

    private func validate() throws {
        let all: [(String, Double)] = [
            (CodingKeys.nearbyHoldSeconds.rawValue, nearbyHoldSeconds),
            (CodingKeys.bluetoothValueFreshSeconds.rawValue, bluetoothValueFreshSeconds),
            (CodingKeys.quietAfterDays.rawValue, quietAfterDays),
            (CodingKeys.tapBudgetSeconds.rawValue, tapBudgetSeconds),
            (CodingKeys.lanFreshSeconds.rawValue, lanFreshSeconds)]
        for (key, value) in all where !(value > 0) || !value.isFinite { throw Invalid(key: key) }
    }

    /// `quietAfterDays` in seconds, for comparing against a time interval.
    var quietAfterSeconds: Double { quietAfterDays * Self.secondsPerDay }
    private static let secondsPerDay: Double = Double(24 * 60 * 60)
}
