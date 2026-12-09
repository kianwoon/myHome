import CommonCrypto
import CryptoKit
import Foundation

// Message layer: command codes, AES-CBC sealing and the key schedule. Pure.
// Follows ha_tuya_ble (MIT): login key = md5(localKey[:6]); session key =
// md5(localKey[:6] + srand) where srand comes from the DEVICE_INFO reply.
// Keys are secrets: nothing here logs, prints or stores one.

public enum TuyaBLECode: UInt16, Sendable {
    case deviceInfo = 0x0000
    case pair = 0x0001
    case sendDPs = 0x0002
    case deviceStatus = 0x0003
    case receiveDP = 0x8001
    case receiveTimeDP = 0x8003
    case receiveSignDP = 0x8004
    case receiveSignTimeDP = 0x8005
    case receiveTime1Request = 0x8011
    case receiveTime2Request = 0x8012
}

/// One decrypted message: `seq`, `responseTo`, `code` (raw, unknown codes are kept), payload.
public struct TuyaBLEMessage: Equatable, Sendable {
    public var seq: UInt32
    public var responseTo: UInt32
    public var rawCode: UInt16
    public var payload: [UInt8]

    public init(seq: UInt32, responseTo: UInt32, code: TuyaBLECode, payload: [UInt8]) {
        self.init(seq: seq, responseTo: responseTo, rawCode: code.rawValue, payload: payload)
    }

    public init(seq: UInt32, responseTo: UInt32, rawCode: UInt16, payload: [UInt8]) {
        self.seq = seq
        self.responseTo = responseTo
        self.rawCode = rawCode
        self.payload = payload
    }

    public var code: TuyaBLECode? { TuyaBLECode(rawValue: rawCode) }
}

/// Payloads can hold key material (the PAIR request carries the key prefix), so a
/// message prints its header and payload length only.
extension TuyaBLEMessage: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "TuyaBLEMessage(seq: \(seq), responseTo: \(responseTo), code: \(rawCode), payload: \(payload.count) bytes)"
    }
    public var debugDescription: String { description }
}

extension TuyaBLEMessage: CustomReflectable {
    public var customMirror: Mirror {
        Mirror(self, children: ["seq": seq, "responseTo": responseTo, "code": rawCode, "payloadBytes": payload.count],
               displayStyle: .struct)
    }
}

/// Login and session keys for one connection. Redacted when printed.
public struct TuyaBLEKeys: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let login: [UInt8]
    private(set) var session: [UInt8]?

    init(credentials: TuyaBLECredentials) {
        login = TuyaBLECrypto.md5(credentials.keyPrefix)
    }

    /// Derives the session key once the DEVICE_INFO reply supplied `srand`.
    mutating func deriveSession(credentials: TuyaBLECredentials, srand: [UInt8]) {
        session = TuyaBLECrypto.md5(credentials.keyPrefix + srand)
    }

    public var description: String { "TuyaBLEKeys(<redacted>)" }
    public var debugDescription: String { description }
}

extension TuyaBLEKeys: CustomReflectable {
    public var customMirror: Mirror { Mirror(self, children: [Mirror.Child](), displayStyle: .struct) }
}

enum TuyaBLECrypto {
    static func md5(_ bytes: [UInt8]) -> [UInt8] { Array(Insecure.MD5.hash(data: bytes)) }

    /// AES-128-CBC, no padding added or removed (the message layer zero-pads itself).
    static func cbc(_ operation: CCOperation, _ input: [UInt8], key: [UInt8], iv: [UInt8]) throws -> [UInt8] {
        guard key.count == TuyaBLEWire.blockSize, iv.count == TuyaBLEWire.blockSize,
              input.count % TuyaBLEWire.blockSize == 0 else {
            throw TuyaBLEError.decryptFailed
        }
        var output = [UInt8](repeating: 0, count: input.count + TuyaBLEWire.blockSize)
        var produced = 0
        let capacity = output.count
        let status = CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), 0, key, key.count, iv,
                             input, input.count, &output, capacity, &produced)
        guard status == kCCSuccess else { throw TuyaBLEError.decryptFailed }
        return Array(output[0..<produced])
    }
}

/// Source of the 16-byte IV. Production uses `TuyaBLEIV.random`; tests inject a fixed one.
public typealias TuyaBLEIVSource = @Sendable () -> [UInt8]

public enum TuyaBLEIV {
    public static let random: TuyaBLEIVSource = {
        var bytes = [UInt8](repeating: 0, count: TuyaBLEWire.blockSize)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        // A failed system RNG must never degrade to a predictable IV.
        precondition(status == errSecSuccess, "system random unavailable")
        return bytes
    }
}

enum TuyaBLEMessageCodec {
    /// Encrypts a message into `flag + iv + ciphertext`. DEVICE_INFO uses the login key
    /// (flag 4); everything else the session key (flag 5).
    static func seal(_ message: TuyaBLEMessage, keys: TuyaBLEKeys, iv: [UInt8]) throws -> [UInt8] {
        let flag: UInt8
        let key: [UInt8]
        if message.code == .deviceInfo {
            flag = TuyaBLEWire.securityFlagLogin
            key = keys.login
        } else {
            guard let session = keys.session else { throw TuyaBLEError.decryptFailed }
            flag = TuyaBLEWire.securityFlagSession
            key = session
        }
        guard message.payload.count <= TuyaBLEWire.maxPayloadLength else { throw TuyaBLEError.invalidValue("payload length") }
        var raw = be32(message.seq) + be32(message.responseTo) + be16(message.rawCode)
        raw += be16(UInt16(message.payload.count)) + message.payload
        raw += be16(TuyaBLEWire.crc16(raw))
        while raw.count % TuyaBLEWire.blockSize != 0 { raw.append(0) }
        return [flag] + iv + (try TuyaBLECrypto.cbc(CCOperation(kCCEncrypt), raw, key: key, iv: iv))
    }

    /// Decrypts `flag + iv + ciphertext`, requiring a valid CRC. Flag 1 and unknown flags are typed errors.
    static func open(_ body: [UInt8], keys: TuyaBLEKeys) throws -> TuyaBLEMessage {
        guard body.count > 1 + TuyaBLEWire.blockSize else { throw TuyaBLEError.badFrame("short body") }
        let flag = body[0]
        let key: [UInt8]
        switch flag {
        case TuyaBLEWire.securityFlagLogin: key = keys.login
        case TuyaBLEWire.securityFlagSession:
            guard let session = keys.session else { throw TuyaBLEError.decryptFailed }
            key = session
        default: throw TuyaBLEError.unsupportedSecurityFlag(flag)
        }
        let iv = Array(body[1..<(1 + TuyaBLEWire.blockSize)])
        let raw = try TuyaBLECrypto.cbc(CCOperation(kCCDecrypt), Array(body[(1 + TuyaBLEWire.blockSize)...]), key: key, iv: iv)
        guard raw.count >= TuyaBLEWire.messageHeaderSize else { throw TuyaBLEError.badFrame("short message") }
        let length = Int(raw[10]) << 8 | Int(raw[11])
        let end = TuyaBLEWire.messageHeaderSize + length
        guard raw.count >= end + 2 else { throw TuyaBLEError.badFrame("payload length") }
        let crc = UInt16(raw[end]) << 8 | UInt16(raw[end + 1])
        guard TuyaBLEWire.crc16(Array(raw[0..<end])) == crc else { throw TuyaBLEError.crcMismatch }
        return TuyaBLEMessage(seq: u32(raw, 0), responseTo: u32(raw, 4),
                              rawCode: UInt16(raw[8]) << 8 | UInt16(raw[9]),
                              payload: Array(raw[TuyaBLEWire.messageHeaderSize..<end]))
    }

    static func be32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8((value >> UInt32(24 - 8 * $0)) & 0xFF) } }
    static func be16(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
    static func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        bytes[at..<(at + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }
}

/// Decoded DEVICE_INFO reply (code 0). `srand` feeds the session key, so it is not printed.
public struct TuyaBLEDeviceInfo: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "TuyaBLEDeviceInfo(device \(deviceVersion), protocol \(protocolVersionText), hardware \(hardwareVersion), bound: \(bound))"
    }
    public var debugDescription: String { description }
    /// Mirrors only the public fields: `srand` feeds the session key and stays out of `dump`.
    public var customMirror: Mirror {
        Mirror(self, children: ["deviceVersion": deviceVersion, "protocolVersion": protocolVersion,
                                "protocolVersionText": protocolVersionText, "hardwareVersion": hardwareVersion,
                                "bound": bound], displayStyle: .struct)
    }

    public let deviceVersion: String
    public let protocolVersion: UInt8
    public let protocolVersionText: String
    public let hardwareVersion: String
    public let bound: Bool
    let srand: [UInt8]

    /// Minimum payload length ha_tuya_ble accepts.
    static let minimumLength = 46

    init(payload: [UInt8]) throws {
        guard payload.count >= Self.minimumLength else { throw TuyaBLEError.deviceInfoInvalid }
        deviceVersion = "\(payload[0]).\(payload[1])"
        protocolVersion = payload[2]
        protocolVersionText = "\(payload[2]).\(payload[3])"
        bound = payload[5] != 0
        srand = Array(payload[6..<12])
        hardwareVersion = "\(payload[12]).\(payload[13])"
    }
}

/// Request payloads.
enum TuyaBLERequests {
    /// PAIR payload: uuid + localKey[:6] + deviceId, zero-padded to 44 bytes (not truncated if longer).
    static let pairPayloadLength = 44

    static func pairPayload(_ credentials: TuyaBLECredentials) -> [UInt8] {
        var out = Array(credentials.uuid.utf8) + credentials.keyPrefix + Array(credentials.deviceID.utf8)
        if out.count < pairPayloadLength { out += [UInt8](repeating: 0, count: pairPayloadLength - out.count) }
        return out
    }
}
