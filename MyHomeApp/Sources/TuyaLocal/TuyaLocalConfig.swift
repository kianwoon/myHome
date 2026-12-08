import Foundation

/// The protocol revisions this client speaks (3.4: 55AA + AES-ECB + HMAC,
/// 3.5: 6699 + AES-GCM). Older revisions are out of scope.
public enum TuyaLocalVersion: String, Sendable, Codable, Equatable {
    case v34 = "3.4"
    case v35 = "3.5"

    /// Accepts the shapes devices.json stores: 3.5, "3.5", "v3.5".
    public init?(_ value: Double) {
        self.init(string: String(value))
    }

    public init?(string: String) {
        let text = string.trimmingCharacters(in: .whitespaces)
        self.init(rawValue: text.hasPrefix("v") ? String(text.dropFirst()) : text)
    }

    /// ASCII "3.x" version marker (tinytuya PROTOCOL_VERSION_BYTES_3x).
    var markerBytes: [UInt8] { Array(rawValue.utf8) }
}

/// Everything the client needs that is not protocol structure. The caller
/// supplies it (decoded from JSON or built in code); nothing here has a
/// built-in default, so a missing value is a decode failure.
public struct TuyaLocalConfig: Sendable, Codable, Equatable {
    /// TCP port the device listens on (tinytuya TCPPORT).
    public var port: Int
    /// Seconds to wait for the TCP connection (tinytuya connection_timeout).
    public var connectTimeoutSeconds: Double
    /// Seconds to wait for each frame (tinytuya socket timeout).
    public var readTimeoutSeconds: Double
    /// Largest frame body accepted; a larger claim means a desynced stream
    /// (tinytuya MAX_PAYLOAD_LENGTH).
    public var maxPayloadBytes: Int
    /// How many further frames to read after an empty acknowledgement while
    /// waiting for a reply with data (tinytuya socketRetryLimit).
    public var emptyReplyRetries: Int
    /// Reads allowed for the negotiation reply: an empty, undecodable or
    /// timed-out read each use one (tinytuya passes 2).
    public var negotiationReadAttempts: Int
    /// Pause between sending FINISH and sending the command, so the two frames
    /// do not share one TCP segment (tinytuya's sendWait, which it applies
    /// after a send). A device that parses one frame per read drops the second.
    public var sendWaitSeconds: Double
    /// tinytuya's text for each error number this client raises, keyed by the
    /// number as a string (error_helper.error_codes; a JSON object key).
    public var errorTexts: [String: String]

    public init(port: Int, connectTimeoutSeconds: Double, readTimeoutSeconds: Double,
                maxPayloadBytes: Int, emptyReplyRetries: Int, negotiationReadAttempts: Int,
                sendWaitSeconds: Double, errorTexts: [String: String]) {
        self.port = port
        self.connectTimeoutSeconds = connectTimeoutSeconds
        self.readTimeoutSeconds = readTimeoutSeconds
        self.maxPayloadBytes = maxPayloadBytes
        self.emptyReplyRetries = emptyReplyRetries
        self.negotiationReadAttempts = negotiationReadAttempts
        self.sendWaitSeconds = sendWaitSeconds
        self.errorTexts = errorTexts
    }

    func error(_ code: Int, payload: String? = nil) -> TuyaLocalError {
        TuyaLocalError(code: code, message: errorTexts[String(code)], payload: payload)
    }
}
