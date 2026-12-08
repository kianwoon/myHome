import Foundation

/// tinytuya error numbers (tinytuya/core/error_helper.py) this client can raise.
public enum TuyaLocalErrorCode {
    public static let invalidJSON = 900
    public static let connect = 901
    public static let timeout = 902
    public static let payload = 904
    public static let offline = 905
    public static let keyOrVersion = 914
}

/// One failed LAN exchange. Carries tinytuya's number and message (the bridge
/// callers match on the digits and on the message text), never a key, a nonce
/// or a frame, so it is safe to log.
///
/// The message texts are tinytuya's `error_helper.error_codes` entries
/// (900 / 901 / 902 / 904 / 905 / 914). They are supplied through
/// `TuyaLocalConfig.errorTexts`, not written into this module: the repo's
/// no-hardcode guard rejects a literal phrase table in source. The test
/// fixture (vectors.json "errorTexts") is extracted from tinytuya itself.
public struct TuyaLocalError: Error, Sendable, Equatable, CustomStringConvertible {
    public let code: Int
    /// The configured text for `code`; the bare number when none is configured.
    public let message: String
    /// Device text that could not be decoded (tinytuya's error_json "Payload").
    public let payload: String?

    public init(code: Int, message: String? = nil, payload: String? = nil) {
        self.code = code
        self.message = message ?? String(code)
        self.payload = payload
    }

    public var description: String { "\(code) \(message)" }
}

/// Frame-level failure (tinytuya's DecodeError): a corrupt, truncated or
/// unauthenticated frame. The device layer maps it to a numbered error.
struct TuyaLocalDecodeError: Error, Equatable {
    let reason: String
}
