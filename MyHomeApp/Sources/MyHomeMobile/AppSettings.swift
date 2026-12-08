import Foundation

/// App-level knobs read from the same bundled plist as the cloud config.
struct AppSettings: Decodable, Equatable, Sendable {
    /// How many times to re-read status after a publish before giving up.
    let statusConfirmAttempts: Int
    /// Pause before each of those reads (the cloud status lags a publish).
    let statusConfirmDelaySeconds: Double

    /// Trailing MAC hex chars shown beside a Briturn light's name so lights
    /// that share a name can be told apart.
    let briturnIdSuffixLength: Int

    init(statusConfirmAttempts: Int, statusConfirmDelaySeconds: Double, briturnIdSuffixLength: Int) {
        self.statusConfirmAttempts = statusConfirmAttempts
        self.statusConfirmDelaySeconds = statusConfirmDelaySeconds
        self.briturnIdSuffixLength = briturnIdSuffixLength
    }

    /// A missing, mistyped or out-of-range key throws a config error naming
    /// the key only.
    static func decode(plist data: Data) throws -> AppSettings {
        let settings: AppSettings
        do {
            settings = try PropertyListDecoder().decode(AppSettings.self, from: data)
        } catch let error as DecodingError {
            throw AppConfig.Failure.invalid(Self.fieldName(of: error))
        }
        guard settings.statusConfirmAttempts > 0 else {
            throw AppConfig.Failure.invalid(CodingKeys.statusConfirmAttempts.rawValue)
        }
        guard settings.statusConfirmDelaySeconds >= 0 else {
            throw AppConfig.Failure.invalid(CodingKeys.statusConfirmDelaySeconds.rawValue)
        }
        guard settings.briturnIdSuffixLength > 0 else {
            throw AppConfig.Failure.invalid(CodingKeys.briturnIdSuffixLength.rawValue)
        }
        return settings
    }

    private enum CodingKeys: String, CodingKey {
        case statusConfirmAttempts, statusConfirmDelaySeconds, briturnIdSuffixLength
    }

    private static func fieldName(of error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, _): return key.stringValue
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            return context.codingPath.last?.stringValue ?? "document"
        @unknown default: return "document"
        }
    }
}
