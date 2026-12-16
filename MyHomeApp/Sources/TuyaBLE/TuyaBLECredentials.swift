import Foundation

/// What the Tuya cloud models call `id`, `key` (the local key), `uuid` and, for Security V2
/// devices, `secKey`. The local key and the security key are secrets: neither is ever part of
/// `description`, `debugDescription`, a `Mirror` (`dump`) or any error value.
public struct TuyaBLECredentials: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let deviceID: String
    public let localKey: String
    public let uuid: String
    /// Security V2 key from the cloud record. Valid only at exactly `secKeyLength` UTF-8 bytes;
    /// anything else makes the credentials unusable (it is never truncated or padded).
    public let secKey: String?

    public init(deviceID: String, localKey: String, uuid: String, secKey: String? = nil) {
        self.deviceID = deviceID
        self.localKey = localKey
        self.uuid = uuid
        self.secKey = secKey
    }

    /// Characters of the local key that take part in login, pairing and the session key.
    static let keyPrefixLength = 6

    /// Required size of a Security V2 key, in UTF-8 bytes.
    public static let secKeyLength = 16

    /// The login/session key material: the first six characters of the local key.
    var keyPrefix: [UInt8] { Array(localKey.prefix(Self.keyPrefixLength).utf8) }

    /// The security key bytes, when one is set and is exactly `secKeyLength` bytes long.
    var secKeyBytes: [UInt8]? {
        guard let secKey else { return nil }
        let bytes = Array(secKey.utf8)
        return bytes.count == Self.secKeyLength ? bytes : nil
    }

    /// False when a `secKey` was given but is not exactly `secKeyLength` UTF-8 bytes.
    public var secKeyIsValid: Bool { secKey == nil || secKeyBytes != nil }

    /// The whole local key (Security V2 hashes all of it, not just the prefix).
    var localKeyBytes: [UInt8] { Array(localKey.utf8) }

    /// True when the key is long enough to derive the login key from.
    var isUsable: Bool {
        localKey.count >= Self.keyPrefixLength && !uuid.isEmpty && !deviceID.isEmpty && secKeyIsValid
    }

    public var description: String {
        "TuyaBLECredentials(id: \(deviceID), key: <redacted>, secKey: \(secKey == nil ? "none" : "<redacted>"))"
    }
    public var debugDescription: String { description }
}

/// `dump` and `Mirror` would otherwise list every stored property, keys included.
extension TuyaBLECredentials: CustomReflectable {
    public var customMirror: Mirror { Mirror(self, children: [Mirror.Child](), displayStyle: .struct) }
}

/// Typed failures. Payloads are short stage names or one-byte result codes, never
/// keys or frame bytes, so the default enum description is safe to print and log.
public enum TuyaBLEError: Error, Equatable, Sendable {
    case invalidCredentials
    case bluetoothUnavailable
    case deviceNotFound
    case unsupportedAdvert(String)
    case connectFailed(String)
    case disconnected
    case writeFailed(String)
    case timeout(String)
    case badFrame(String)
    case crcMismatch
    case decryptFailed
    case unsupportedSecurityFlag(UInt8)
    case deviceInfoInvalid
    case unsupportedProtocol(UInt8)
    case pairRejected(UInt8)
    case statusRejected(UInt8)
    case invalidValue(String)
    /// A connect or live link already exists for this peripheral; the caller serializes per device.
    case busy
    /// The device-info reply says the device is not bound to an account. Nothing was paired.
    case deviceNotBound
    /// A protocol 4 write came back with a non-zero result byte.
    case writeRejected(UInt8)
    /// A Wi-Fi payload that does not fit one frame (sub-packeting is not implemented). Sizes only.
    case payloadTooLarge(size: Int, limit: Int)
    /// The device's DEVICE_INFO does not announce Wi-Fi list scanning (combosFlag bit 0 clear or absent).
    case wifiScanUnsupported
    /// A `set` whose write frames were all sent, but the device gave no confirmation (its report, or for
    /// protocol 4 its reply) in the time allowed. The change may or may not have happened. Unlike
    /// `timeout`/`deviceNotFound`/`connectFailed`, the command did reach the radio.
    case notConfirmed
}
