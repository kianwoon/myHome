import Foundation

/// Numeric classes mirrored from the tinytuya error table (AppApiError.number).
public enum TuyaErrorNumber {
    public static let connect = 901
    public static let timeout = 902
    public static let cloudResponse = 910
    public static let cloudToken = 911
    public static let cloud = 913
    /// Local to this client: the config is missing or invalid.
    public static let config = 900
}

/// One failed App API call. Carries a code and a class number only: never the
/// request, the sid, the signature or the password, so it is safe to log.
public struct TuyaCloudError: Error, Sendable, Equatable, CustomStringConvertible {
    public let code: String
    public let number: Int
    /// True when the session id is missing or expired (a re-login may fix it).
    public let isSession: Bool

    public init(code: String, number: Int = TuyaErrorNumber.cloud, isSession: Bool = false) {
        self.code = code
        self.number = number
        self.isSession = isSession
    }

    public var description: String { code }

    /// The request never got an answer (timeout or no connection), as opposed to the cloud refusing it.
    public var isUnreached: Bool { number == TuyaErrorNumber.connect || number == TuyaErrorNumber.timeout }

    static func session(_ code: String) -> TuyaCloudError {
        TuyaCloudError(code: code, number: TuyaErrorNumber.cloud, isSession: true)
    }

    static func badResponse() -> TuyaCloudError {
        TuyaCloudError(code: "BAD_RESPONSE", number: TuyaErrorNumber.cloudResponse)
    }

    /// Config problems name the offending field, never its value.
    static func config(_ field: String) -> TuyaCloudError {
        TuyaCloudError(code: "CONFIG_INVALID:" + field, number: TuyaErrorNumber.config)
    }
}
