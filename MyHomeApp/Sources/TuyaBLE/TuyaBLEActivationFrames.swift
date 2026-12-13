import CryptoKit
import Foundation

// Wire layouts of the BLE activation of an unbound Wi-Fi + BLE (deviceType 404) device:
// the DEVICE_INFO facts, the zero-key PAIR request, the FETCH_WIFI_INFO (code 26) reply,
// the SEND_DEV_ACTIVATE_INFO (code 27) chunker, and the cloud request/response shapes
// the activator hands to its cloud. Pure (no radio, no network). Offsets follow
// docs/tuya-ble-activation.md ("PlugPlay spec for deviceType 404"); a frame that does not
// fit is rejected, never guessed at. Everything here that holds key material prints redacted.

/// Protocol definition of the activation exchange (not tunables).
public enum TuyaBLEActivationWire {
    // DEVICE_INFO reply offsets (decrypted payload).
    static let deviceVersionIndex = 0
    static let protocolMajorIndex = 2
    static let protocolMinorIndex = 3
    static let flagByteIndex = 4
    static let isBindIndex = 5
    static let srandRange = 6..<12
    static let authKeyRange = 14..<46
    static let flag2Index = 54
    static let oldDevIDRange = 55..<77
    static let capabilityRange = 85..<88
    // Flag byte (offset 4) bits.
    static let flagNeedAuthBit: UInt8 = 0x02
    static let flagBeaconKeyBit: UInt8 = 0x10
    static let flagPlugPlayBit: UInt8 = 0x20
    /// Protocol versions from which the cloud wants the first half of the hex authKey.
    static let hexAuthKeyMinimumProtocol = 33
    static let hexAuthKeyCharacters = 32

    // PAIR (code 1) under flag 12 with zero keys.
    static let pairUUIDLength = 16
    static let pairUUIDHexLength = 20
    static let pairUUIDPad: UInt8 = 0xFF
    static let pairLoginKeyLength = 6
    static let pairDevIDLength = 22
    static let pairKeyLength = 16
    static let pairVerifyLength = 4
    static let pairBeaconByte: UInt8 = 0x00
    /// PAIR reply byte 0: paired now / already paired.
    static let pairOKResults: Set<UInt8> = [0, 2]

    // FETCH_WIFI_INFO (code 26) reply offsets.
    static let wifiProtocolRange = 1..<3
    static let wifiDevAttributeRange = 3..<7
    static let wifiBaselineRange = 7..<9
    static let wifiSoftRange = 9..<12
    static let wifiCADRange = 12..<15
    static let wifiCDRange = 15..<18
    static let wifiModuleSoftRange = 18..<21
    static let wifiModuleOTAIndex = 21
    static let wifiModuleOnlineIndex = 22
    static let wifiIsFKIndex = 23
    static let wifiOptionsOTAIndex = 24
    static let wifiNeedSchemaIndex = 25
    static let wifiPacketMaxRange = 26..<28
    static let wifiProductKeyRange = 34..<50
    static let wifiFirmwareKeyRange = 50..<66
    static let wifiDevIDRange = 66..<88
    static let wifiUUIDLengthIndex = 88
    static let wifiMinimumLength = 89

    // SEND_DEV_ACTIVATE_INFO (code 27).
    /// "Version 2" nibble of the first chunk's header.
    static let chunkVersionByte: UInt8 = 0x20
    static let chunkReplyDone: UInt8 = 0
    static let chunkReplyNext: UInt8 = 1
    static let chunkReplyError: UInt8 = 2
    static let chunkReplyUnknown: UInt8 = 3
}

// MARK: - DEVICE_INFO

public enum TuyaBLEActivationRefusal: String, Equatable, Sendable {
    case decryptFailed
    case malformedInfo
    /// The device wants the certificate exchange (codes 21-23), which is not implemented.
    case needsDeviceAuth
    /// The device says it is bound and carries a device id of an earlier binding.
    case boundElsewhere
}

/// The DEVICE_INFO fields activation reads. `srand` and `authKey` are secrets: they are not in
/// `description`, `dump` or any log line.
public struct TuyaBLEActivationInfo: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let deviceVersion: String
    public let protocolMajor: UInt8
    public let protocolMinor: UInt8
    public let flagByte: UInt8
    public let isBind: Bool
    public let flag2: UInt8?
    public let oldDevID: String
    /// Three capability bytes, when the reply is long enough to carry them.
    public let capability: [UInt8]?
    public let payloadLength: Int
    let srand: [UInt8]
    let authKey: [UInt8]

    public init(payload: [UInt8]) throws {
        guard payload.count >= TuyaBLEDeviceInfo.minimumLength else { throw TuyaBLEError.deviceInfoInvalid }
        let wire = TuyaBLEActivationWire.self
        deviceVersion = "\(payload[wire.deviceVersionIndex]).\(payload[wire.deviceVersionIndex + 1])"
        protocolMajor = payload[wire.protocolMajorIndex]
        protocolMinor = payload[wire.protocolMinorIndex]
        flagByte = payload[wire.flagByteIndex]
        isBind = payload[wire.isBindIndex] != 0
        srand = Array(payload[wire.srandRange])
        authKey = Array(payload[wire.authKeyRange])
        flag2 = payload.count > wire.flag2Index ? payload[wire.flag2Index] : nil
        if payload.count >= wire.oldDevIDRange.upperBound {
            let region = payload[wire.oldDevIDRange]
            let text = region.prefix { $0 != 0 }
            // A region that is not ASCII text still counts as "an id is there".
            oldDevID = String(bytes: text, encoding: .ascii) ?? String(repeating: "?", count: text.count)
        } else {
            oldDevID = ""
        }
        capability = payload.count >= wire.capabilityRange.upperBound ? Array(payload[wire.capabilityRange]) : nil
        payloadLength = payload.count
    }

    public var protocolVersionNumber: Int { Int(protocolMajor) * 10 + Int(protocolMinor) }
    public var protocolText: String { "\(protocolMajor).\(protocolMinor)" }
    public var needsDeviceAuth: Bool { flagByte & TuyaBLEActivationWire.flagNeedAuthBit != 0 }
    public var needsBeaconKey: Bool { flagByte & TuyaBLEActivationWire.flagBeaconKeyBit != 0 }
    public var plugPlay: Bool { flagByte & TuyaBLEActivationWire.flagPlugPlayBit != 0 }
    public var hasOldDevID: Bool { !oldDevID.isEmpty }

    /// Why activation must not go on, or nil. A wrong key never gets this far (the reply would
    /// not have opened); a device that needs the certificate exchange or is bound to an earlier id is refused.
    public var refusal: TuyaBLEActivationRefusal? {
        if needsDeviceAuth { return .needsDeviceAuth }
        if isBind && hasOldDevID { return .boundElsewhere }
        return nil
    }

    /// The device's own authorization key as the cloud wants it: from protocol 3.3 the first half
    /// of its lower-case hex, before that base64(md5(authKey)).
    var cloudEncryptedAuthKey: String {
        if protocolVersionNumber >= TuyaBLEActivationWire.hexAuthKeyMinimumProtocol {
            let hex = authKey.map { String(format: "%02x", $0) }.joined()
            return String(hex.prefix(TuyaBLEActivationWire.hexAuthKeyCharacters))
        }
        return Data(TuyaBLECrypto.md5(authKey)).base64EncodedString()
    }

    public var description: String {
        "TuyaBLEActivationInfo(device \(deviceVersion), protocol \(protocolText), bound: \(isBind), length \(payloadLength))"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror {
        Mirror(self, children: ["deviceVersion": deviceVersion, "protocol": protocolText, "isBind": isBind,
                                "flagByte": flagByte, "payloadLength": payloadLength], displayStyle: .struct)
    }

    /// Diagnostics: every non-secret fact, one per line.
    public var summaryLines: [String] {
        var lines = ["sv \(deviceVersion), pv \(protocolText)",
                     "flag byte \(Self.bits(flagByte)): needAuth(bit1) \(needsDeviceAuth), beaconKey(bit4) \(needsBeaconKey), plugPlay(bit5) \(plugPlay)",
                     "isBind \(isBind)",
                     "flag2 (byte 54) \(flag2.map(Self.bits) ?? "absent")",
                     "old devId present \(hasOldDevID)"]
        lines.append("capability \(capability.map { $0.map { String(format: "%02X", $0) }.joined(separator: " ") } ?? "absent")")
        lines.append("payload length \(payloadLength)")
        return lines
    }

    private static func bits(_ byte: UInt8) -> String {
        let digits = String(byte, radix: 2)
        return "0x" + String(format: "%02X", byte) + " = " + String(repeating: "0", count: UInt8.bitWidth - digits.count) + digits
    }
}

// MARK: - PAIR (zero keys)

/// The two bytes of PAIR that differ between the SDK (5.17.2) and a Smart Life 4.8 capture.
public struct TuyaBLEActivationPairLayout: Equatable, Sendable {
    /// The byte after the (always zero) beacon byte: 0x01 in the SDK, 0x05 in the capture.
    public var marker: UInt8
    /// Bytes after the 4 verify bytes: none in the SDK, `02 00 01` in the capture.
    public var trailer: [UInt8]

    public init(marker: UInt8, trailer: [UInt8]) {
        self.marker = marker
        self.trailer = trailer
    }
}

enum TuyaBLEActivationFrames {
    /// `uuid16 + 6x00 + 22x00 + 00 + marker + 16x00 + 16x00 + 4x00 + trailer`: 82 bytes plus the trailer.
    static func pairPayload(uuid: String, layout: TuyaBLEActivationPairLayout) throws -> [UInt8] {
        let wire = TuyaBLEActivationWire.self
        var out = try uuid16(uuid)
        out += [UInt8](repeating: 0, count: wire.pairLoginKeyLength + wire.pairDevIDLength)
        out += [wire.pairBeaconByte, layout.marker]
        out += [UInt8](repeating: 0, count: 2 * wire.pairKeyLength + wire.pairVerifyLength)
        return out + layout.trailer
    }

    /// The uuid as 16 bytes: ASCII as is; a 20-character uuid is hex-decoded first; short ones are padded with 0xFF.
    static func uuid16(_ uuid: String) throws -> [UInt8] {
        let wire = TuyaBLEActivationWire.self
        var bytes = Array(uuid.utf8)
        if bytes.count == wire.pairUUIDHexLength, let decoded = hexDecode(uuid) { bytes = decoded }
        guard !bytes.isEmpty, bytes.count <= wire.pairUUIDLength else { throw TuyaBLEError.invalidValue("uuid length") }
        return bytes + [UInt8](repeating: wire.pairUUIDPad, count: wire.pairUUIDLength - bytes.count)
    }

    static func hexDecode(_ text: String) -> [UInt8]? {
        let chars = Array(text.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        var index = 0
        while index < chars.count {
            guard let byte = UInt8(String(decoding: chars[index..<(index + 2)], as: UTF8.self), radix: 16) else { return nil }
            out.append(byte)
            index += 2
        }
        return out
    }

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
}

// MARK: - FETCH_WIFI_INFO (code 26)

/// The device facts the cloud activation needs. Not secret (versions, product key, devId, uuid).
public struct TuyaBLEWifiDevInfo: Equatable, Sendable {
    public let protocolVersion: String
    public let devAttribute: UInt32
    public let baselineVersion: String
    public let softVersion: String
    public let cadVersion: String
    public let cdVersion: String
    public let moduleSoftVersion: String
    public let moduleOTAChannel: Int
    public let moduleOnline: Bool
    public let isFK: Bool
    public let optionsOTAChannel: Int
    public let needSchema: Bool
    public let packetMaxSize: Int
    public let productKey: String
    public let firmwareKey: String
    public let devID: String
    public let uuid: String
    public let udf: String

    public init(payload: [UInt8]) throws {
        let wire = TuyaBLEActivationWire.self
        guard payload.count >= wire.wifiMinimumLength else { throw TuyaBLEError.badFrame("wifi info length") }
        func triple(_ range: Range<Int>) -> String { range.map { String(payload[$0]) }.joined(separator: ".") }
        func text(_ bytes: ArraySlice<UInt8>) -> String { String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self) }
        protocolVersion = triple(wire.wifiProtocolRange)
        devAttribute = payload[wire.wifiDevAttributeRange].reduce(0) { $0 << 8 | UInt32($1) }
        baselineVersion = triple(wire.wifiBaselineRange)
        softVersion = triple(wire.wifiSoftRange)
        cadVersion = triple(wire.wifiCADRange)
        cdVersion = triple(wire.wifiCDRange)
        moduleSoftVersion = triple(wire.wifiModuleSoftRange)
        moduleOTAChannel = Int(payload[wire.wifiModuleOTAIndex])
        moduleOnline = payload[wire.wifiModuleOnlineIndex] == 1
        isFK = payload[wire.wifiIsFKIndex] == 1
        optionsOTAChannel = Int(payload[wire.wifiOptionsOTAIndex])
        needSchema = payload[wire.wifiNeedSchemaIndex] & 1 == 1
        packetMaxSize = Int(payload[wire.wifiPacketMaxRange.lowerBound]) << 8 | Int(payload[wire.wifiPacketMaxRange.lowerBound + 1])
        productKey = text(payload[wire.wifiProductKeyRange])
        firmwareKey = text(payload[wire.wifiFirmwareKeyRange])
        devID = text(payload[wire.wifiDevIDRange])
        let uuidLength = Int(payload[wire.wifiUUIDLengthIndex])
        let uuidEnd = wire.wifiMinimumLength + uuidLength
        guard payload.count >= uuidEnd else { throw TuyaBLEError.badFrame("wifi info uuid") }
        uuid = text(payload[wire.wifiMinimumLength..<uuidEnd])
        // optionsUdf: length byte then text; absent in a short reply.
        if payload.count > uuidEnd {
            let udfEnd = min(payload.count, uuidEnd + 1 + Int(payload[uuidEnd]))
            udf = text(payload[(uuidEnd + 1)..<udfEnd])
        } else {
            udf = ""
        }
    }
}

// MARK: - SEND_DEV_ACTIVATE_INFO (code 27)

/// What the device answers to one code-27 chunk.
public enum TuyaBLEChunkReply: Equatable, Sendable {
    case done
    case next
    /// 2: the device rejected the chunk. 3: unknown error.
    case rejected(UInt8)
    case malformed

    init(payload: [UInt8]) {
        guard let status = payload.first else { self = .malformed; return }
        switch status {
        case TuyaBLEActivationWire.chunkReplyDone: self = .done
        case TuyaBLEActivationWire.chunkReplyNext: self = .next
        case TuyaBLEActivationWire.chunkReplyError, TuyaBLEActivationWire.chunkReplyUnknown: self = .rejected(status)
        default: self = .malformed
        }
    }
}

enum TuyaBLEActivationChunker {
    /// Chunk k = `varint(k)`, then (k == 0 only) `varint(total length)` and the version byte, then as much of
    /// `json` as fits in `max(packetMaxSize, floor)` bytes including that header.
    static func chunks(json: [UInt8], packetMaxSize: Int, floor: Int) -> [[UInt8]] {
        let size = max(packetMaxSize, floor)
        var out: [[UInt8]] = []
        var offset = 0
        var number = 0
        repeat {
            var header = TuyaBLEWire.packVarint(number)
            if number == 0 { header += TuyaBLEWire.packVarint(json.count) + [TuyaBLEActivationWire.chunkVersionByte] }
            let take = min(max(size - header.count, 1), json.count - offset)
            out.append(header + json[offset..<(offset + take)])
            offset += take
            number += 1
        } while offset < json.count
        return out
    }
}

/// Compact JSON assembled from fragments, so a value the cloud sent keeps its type.
enum TuyaBLEActivationJSON {
    static func quote(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 { out += String(format: "\\u%04x", scalar.value) } else { out.unicodeScalars.append(scalar) }
            }
        }
        return out + "\""
    }

    /// `{"k":fragment,...}` in the given order.
    static func object(_ pairs: [(String, String)]) -> String {
        "{" + pairs.map { quote($0.0) + ":" + $0.1 }.joined(separator: ",") + "}"
    }

    // Code-27 object keys (protocol definition).
    static let schemaKey = "schema"
    static let schemaIDKey = "schemaId"
    static let devIDKey = "devId"
    static let secKeyKey = "secKey"
    static let localKeyKey = "localKey"
    static let keyOrder = ["capability", "resetFactory"]
    static let trailingKeys = ["stdTimeZone", "timeZone", "dstIntervals"]

    /// The code-27 JSON: schema and schemaId only when the device asked for them (`needSchema`),
    /// then devId, capability, resetFactory, secKey, the time-zone fields and localKey. A field the
    /// cloud did not send is left out. `packetMaxSize` is deliberately not part of it.
    static func activateInfo(_ result: TuyaBLEActivateResult, needSchema: Bool) -> [UInt8] {
        var pairs: [(String, String)] = []
        if needSchema {
            for key in [schemaKey, schemaIDKey] { if let value = result.fields[key] { pairs.append((key, value)) } }
        }
        pairs.append((devIDKey, quote(result.devID)))
        for key in keyOrder { if let value = result.fields[key] { pairs.append((key, value)) } }
        pairs.append((secKeyKey, quote(result.secKey)))
        for key in trailingKeys { if let value = result.fields[key] { pairs.append((key, value)) } }
        pairs.append((localKeyKey, quote(result.localKey)))
        return Array(object(pairs).utf8)
    }
}

// MARK: - Cloud shapes

public enum TuyaBLEActivateValue: Equatable, Sendable {
    case string(String)
    case int(Int)
}

/// One `thing.m.dm.device.active` post field.
public struct TuyaBLEActivateField: Equatable, Sendable {
    public let key: String
    public let value: TuyaBLEActivateValue
    public init(key: String, value: TuyaBLEActivateValue) {
        self.key = key
        self.value = value
    }
}

/// The activation post body. It carries the activation token and the device's authorization
/// key, so it prints only its field names.
public struct TuyaBLEActivateRequest: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let fields: [TuyaBLEActivateField]
    public init(fields: [TuyaBLEActivateField]) { self.fields = fields }
    public var description: String { "TuyaBLEActivateRequest(fields: \(fields.map(\.key).joined(separator: ",")))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [Mirror.Child](), displayStyle: .struct) }
}

/// The cloud's answer to the activation call. `localKey` and `secKey` are secrets.
public struct TuyaBLEActivateResult: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let devID: String
    public let localKey: String
    public let secKey: String
    public let resultCode: String
    public let relyCloud: Bool
    public let errorCode: String?
    /// Compact JSON of the other fields the device is sent (`schema`, `schemaId`, `capability`,
    /// `resetFactory`, `stdTimeZone`, `timeZone`, `dstIntervals`), by key, exactly as the cloud typed them.
    public let fields: [String: String]

    public init(devID: String, localKey: String, secKey: String, resultCode: String, relyCloud: Bool,
                errorCode: String?, fields: [String: String]) {
        self.devID = devID
        self.localKey = localKey
        self.secKey = secKey
        self.resultCode = resultCode
        self.relyCloud = relyCloud
        self.errorCode = errorCode
        self.fields = fields
    }

    public var description: String {
        "TuyaBLEActivateResult(resultCode: \(resultCode), relyCloud: \(relyCloud), keys: <redacted>)"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror {
        Mirror(self, children: ["resultCode": resultCode, "relyCloud": relyCloud], displayStyle: .struct)
    }
}

/// The key and IV `m.thing.device.auth.key.get` returned, as hex text. Secrets.
public struct TuyaBLEActivationAuthKey: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let keyHex: String
    public let ivHex: String
    public init(keyHex: String, ivHex: String) {
        self.keyHex = keyHex
        self.ivHex = ivHex
    }
    public var description: String { "TuyaBLEActivationAuthKey(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [Mirror.Child](), displayStyle: .struct) }
}

/// The device record as the cloud reports it after activation. Secrets.
public struct TuyaBLEFetchedDevice: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let localKey: String
    public let secKey: String?
    public init(localKey: String, secKey: String?) {
        self.localKey = localKey
        self.secKey = secKey
    }
    public var description: String { "TuyaBLEFetchedDevice(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [Mirror.Child](), displayStyle: .struct) }
}
