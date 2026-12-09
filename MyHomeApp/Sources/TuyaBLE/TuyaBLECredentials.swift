import Foundation

/// What the Tuya cloud models call `id`, `key` (the local key) and `uuid`.
/// The local key is a secret: it is never part of `description`, `debugDescription`
/// or any error value.
public struct TuyaBLECredentials: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let deviceID: String
    public let localKey: String
    public let uuid: String

    public init(deviceID: String, localKey: String, uuid: String) {
        self.deviceID = deviceID
        self.localKey = localKey
        self.uuid = uuid
    }

    /// Characters of the local key that take part in login, pairing and the session key.
    static let keyPrefixLength = 6

    /// The login/session key material: the first six characters of the local key.
    var keyPrefix: [UInt8] { Array(localKey.prefix(Self.keyPrefixLength).utf8) }

    /// True when the key is long enough to derive the login key from.
    var isUsable: Bool { localKey.count >= Self.keyPrefixLength && !uuid.isEmpty && !deviceID.isEmpty }

    public var description: String { "TuyaBLECredentials(id: \(deviceID), key: <redacted>)" }
    public var debugDescription: String { description }
}

/// `dump` and `Mirror` would otherwise list every stored property, key included.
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
}
