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
    /// Protocol 4 datapoint write (version 0, seq u32, records with a 2-byte length).
    case sendDPsV4 = 0x0027
    /// Wi-Fi combo devices: read the device's facts (26), deliver the cloud keys (27).
    case fetchWifiInfo = 0x001A
    case sendActivateInfo = 0x001B
    /// Release of a stale binding (SDK code 20, empty payload; the reply's first byte 0 = done).
    case release = 0x0014
    /// Wi-Fi info for a bound device, non-PSK variant (SDK code 28; the reply's first byte is the status).
    case sendWifiInfo = 0x001C
    /// App-to-device data channel (PSK Wi-Fi info); the reply is 2 flag bytes + a status byte.
    case sendAppData = 0x801B
    /// Asks the device to scan for nearby Wi-Fi networks (SDK FetchWiFiListInstruction). The list
    /// comes back as an `activateStatus` notification with subcode 3, not as a reply to this.
    case fetchWifiList = 0x801E
    /// Device notification about the Wi-Fi join (subcode 4: progress JSON) or a scan result
    /// (subcode 3: Wi-Fi list JSON). Never acknowledged.
    case activateStatus = 0x801F
    /// Protocol 3 Wi-Fi join result, device to app (SDK command 34, `WiFiConfigResultRep`): one
    /// byte, the result type. The app acks it with the same code and payload `00`.
    case wifiJoinResult = 0x0022
    /// Protocol 3 device network status, device to app (SDK command 30): one byte.
    case netStatus = 0x001E
    case receiveDP = 0x8001
    case receiveTimeDP = 0x8003
    case receiveSignDP = 0x8004
    case receiveSignTimeDP = 0x8005
    /// Protocol 4 reports: 7-byte header, then (0x8007 only) a time block, then the DP list.
    case receiveDPV4 = 0x8006
    case receiveTimeDPV4 = 0x8007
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

/// Which key schedule (and security flags) a connection uses.
public enum TuyaBLESecurity: Equatable, Sendable {
    /// Flags 4/5, keyed with the first six characters of the local key.
    case classic
    /// Flags 14/15 (Security V2), keyed with the whole local key plus the cloud sec_key.
    case v2
    /// Flags 11/12: an unbound device, keyed by the cloud's per-device key (no credentials).
    case activation
    /// The release frame (code 20): one key and one IV for every frame, under the given flag (16 or 1).
    case release(flag: UInt8)

    var loginFlag: UInt8 {
        switch self {
        case .classic: return TuyaBLEWire.securityFlagLogin
        case .v2: return TuyaBLEWire.securityFlagLoginV2
        case .activation: return TuyaBLEWire.securityFlagActivationInfo
        case .release(let flag): return flag
        }
    }
    var sessionFlag: UInt8 {
        switch self {
        case .classic: return TuyaBLEWire.securityFlagSession
        case .v2: return TuyaBLEWire.securityFlagSessionV2
        case .activation: return TuyaBLEWire.securityFlagActivationSession
        case .release(let flag): return flag
        }
    }
    var isRelease: Bool {
        if case .release = self { return true }
        return false
    }
}

/// Login and session keys for one connection. Redacted when printed.
public struct TuyaBLEKeys: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let login: [UInt8]
    private(set) var session: [UInt8]?
    let security: TuyaBLESecurity
    /// Activation only: the DEVICE_INFO request is sealed with this IV (the cloud's `random`),
    /// not a fresh one. Nil for every other schedule.
    private(set) var fixedLoginIV: [UInt8]?
    /// Activation only: the Security V2 keys (flags 14/15) the device switches to once it holds the
    /// cloud's keys, so a reply sent under them still opens. Receive only.
    private(set) var boundKeys: (login: [UInt8], session: [UInt8])?

    /// Key material hashed into the login key and (with srand) the session key.
    /// Classic: the first six local-key characters. V2: local key + sec_key; without a valid
    /// sec_key there is no V2 key schedule, and the classic one is used instead of guessing.
    private static func material(_ credentials: TuyaBLECredentials, _ security: TuyaBLESecurity) -> [UInt8] {
        if security == .v2, let secKey = credentials.secKeyBytes { return credentials.localKeyBytes + secKey }
        return credentials.keyPrefix
    }

    init(credentials: TuyaBLECredentials, security: TuyaBLESecurity = .classic) {
        self.security = security
        login = TuyaBLECrypto.md5(Self.material(credentials, security))
    }

    /// Activation keys (flags 11/12): `activationKey` is the cloud's hex-decoded key and
    /// `fixedIV` its hex-decoded `random`; both must be one AES block.
    init(activationKey: [UInt8], fixedIV: [UInt8]) throws {
        guard activationKey.count == TuyaBLEWire.blockSize, fixedIV.count == TuyaBLEWire.blockSize else {
            throw TuyaBLEError.invalidValue("activation key size")
        }
        security = .activation
        login = activationKey
        fixedLoginIV = fixedIV
    }

    /// Release keys (code 20): the cloud's hex-decoded key and `random`, both one AES block, under `flag`.
    init(releaseKey: [UInt8], iv: [UInt8], flag: UInt8) throws {
        guard releaseKey.count == TuyaBLEWire.blockSize, iv.count == TuyaBLEWire.blockSize else {
            throw TuyaBLEError.invalidValue("release key size")
        }
        security = .release(flag: flag)
        login = releaseKey
        fixedLoginIV = iv
    }

    /// Prepares the flags 14/15 keys, md5(localKey + secKey) and md5(localKey + secKey + srand), for opening replies.
    mutating func prepareBound(localKey: [UInt8], secKey: [UInt8], srand: [UInt8]) {
        let material = localKey + secKey
        boundKeys = (TuyaBLECrypto.md5(material), TuyaBLECrypto.md5(material + srand))
    }

    /// Derives the activation session key, md5(login key + srand).
    mutating func deriveActivationSession(srand: [UInt8]) {
        session = TuyaBLECrypto.md5(login + srand)
    }

    /// Derives the session key once the DEVICE_INFO reply supplied `srand`.
    mutating func deriveSession(credentials: TuyaBLECredentials, srand: [UInt8]) {
        session = TuyaBLECrypto.md5(Self.material(credentials, security) + srand)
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
        var iv = iv
        if message.code == .deviceInfo || keys.security.isRelease {
            flag = keys.security.loginFlag
            key = keys.login
            if let fixed = keys.fixedLoginIV { iv = fixed }
        } else {
            guard let session = keys.session else { throw TuyaBLEError.decryptFailed }
            flag = keys.security.sessionFlag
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
        // The SDK's unbind receiver opens a reply with the release key whatever its flag says.
        case _ where keys.security.isRelease: key = keys.login
        case keys.security.loginFlag: key = keys.login
        case keys.security.sessionFlag:
            guard let session = keys.session else { throw TuyaBLEError.decryptFailed }
            key = session
        case TuyaBLEWire.securityFlagLoginV2 where keys.boundKeys != nil: key = keys.boundKeys!.login
        case TuyaBLEWire.securityFlagSessionV2 where keys.boundKeys != nil: key = keys.boundKeys!.session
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
    /// What the Wi-Fi send needs from the tail (security flag and level, packet size).
    public let wifi: TuyaBLEWifiCapabilities
    let srand: [UInt8]

    /// Minimum payload length ha_tuya_ble accepts.
    static let minimumLength = 46

    init(payload: [UInt8]) throws {
        guard payload.count >= Self.minimumLength else { throw TuyaBLEError.deviceInfoInvalid }
        deviceVersion = "\(payload[0]).\(payload[1])"
        protocolVersion = payload[2]
        protocolVersionText = "\(payload[2]).\(payload[3])"
        bound = payload[5] != 0
        wifi = TuyaBLEWifiCapabilities(payload: payload)
        srand = Array(payload[6..<12])
        hardwareVersion = "\(payload[12]).\(payload[13])"
    }

    // DEVICE_INFO layout past the fixed head (docs/tuya-ble-activation.md §3), for the trace only.
    static let capabilityRange = 85..<88
    static let variableTailStart = 95

    /// Non-secret summary of the DEVICE_INFO tail: the capability bytes, then the length-prefixed
    /// fields (fwKey, zigbeeMac, OTA list, packetMaxSize, securityLevel, combosFlag) as lengths, and
    /// the values of the last three only. The fwKey value is never printed. Decides Wi-Fi 1002 vs 1007.
    static func traceTail(_ payload: [UInt8]) -> String {
        guard payload.count >= capabilityRange.upperBound else { return "tail: length \(payload.count)" }
        let capability = payload[capabilityRange].map { String(format: "%02x", $0) }.joined()
        var fields: [String] = []
        var index = variableTailStart
        while index < payload.count {
            let length = Int(payload[index])
            let end = min(index + 1 + length, payload.count)
            let value = payload[(index + 1)..<end]
            // Only the first two fields (fwKey, zigbeeMac) are withheld; later ones are flags and sizes.
            fields.append(fields.count < 2 ? "len \(length)"
                          : "len \(length) " + value.map { String(format: "%02x", $0) }.joined())
            index = end
        }
        return "capability \(capability), length \(payload.count), tail [\(fields.joined(separator: "; "))]"
    }
}

/// Request payloads.
enum TuyaBLERequests {
    /// PAIR payload: uuid + localKey[:6] + deviceId, zero-padded to 44 bytes (not truncated if longer).
    static let pairPayloadLength = 44

    /// Security V2 pair extension, as the Smart Life app sends it to protocol-4.8 firmware
    /// (captured 2026-12-10): a marker, the full local key, the sec_key, then a trailer.
    /// Firmware with Security V2 enabled drops the link on the bare 44-byte pair.
    static let v2PairMarker: [UInt8] = [0x00, 0x05]
    static let v2PairTrailer: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x01]

    static func pairPayload(_ credentials: TuyaBLECredentials, securityV2: Bool) -> [UInt8] {
        var out = pairPayload(credentials)
        if securityV2, let secKey = credentials.secKeyBytes {
            out += v2PairMarker + credentials.localKeyBytes + secKey + v2PairTrailer
        }
        return out
    }

    static func pairPayload(_ credentials: TuyaBLECredentials) -> [UInt8] {
        var out = Array(credentials.uuid.utf8) + credentials.keyPrefix + Array(credentials.deviceID.utf8)
        if out.count < pairPayloadLength { out += [UInt8](repeating: 0, count: pairPayloadLength - out.count) }
        return out
    }
}
