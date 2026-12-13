import CommonCrypto
import Foundation

// Advert decoding (pure). Layout and key derivation follow ha_tuya_ble
// (MIT, tuya_ble.py _decode_advertisement_data):
//   service data A201: byte 0 = type (0), bytes 1... = product id
//   manufacturer data 0x07D0 (bleak strips the company id, CoreBluetooth keeps it):
//     [0..1] company id little-endian, [2] flags (bit 7 = bound), [3] protocol version,
//     [4..7] unused here, [8...] AES-CBC ciphertext of the device UUID
//   key = md5(product id), IV = key. The plaintext is the device *uuid* (what the
//   cloud calls `uuid`), not the device id, so adverts match credentials by uuid.
// FD50 identity records of protocol 4 are decoded (see decodeProtocol4). Beacons, other
// versions (5...), compressed identities and A201 versions other than 3 are reported, never guessed at.

public struct TuyaBLEAdvertisement: Equatable, Sendable {
    /// Service data keyed by upper-case 16-bit UUID (for example "A201").
    public var serviceData: [String: [UInt8]]
    public var serviceUUIDs: [String]
    /// Manufacturer data as CoreBluetooth reports it, company id included.
    public var manufacturerData: [UInt8]?
    public var localName: String?

    public init(serviceData: [String: [UInt8]] = [:], serviceUUIDs: [String] = [],
                manufacturerData: [UInt8]? = nil, localName: String? = nil) {
        self.serviceData = serviceData
        self.serviceUUIDs = serviceUUIDs
        self.manufacturerData = manufacturerData
        self.localName = localName
    }
}

/// One heard advert (possibly merged from several callbacks by the transport).
public struct TuyaBLEAdvertReport: Equatable, Sendable {
    public let peripheralID: String
    public let rssi: Int
    public let advertisement: TuyaBLEAdvertisement

    public init(peripheralID: String, rssi: Int, advertisement: TuyaBLEAdvertisement) {
        self.peripheralID = peripheralID
        self.rssi = rssi
        self.advertisement = advertisement
    }
}

public struct TuyaBLEAdvertInfo: Equatable, Sendable {
    public let bound: Bool
    public let protocolVersion: UInt8
    /// The device uuid recovered from the advert; compare with `TuyaBLECredentials.uuid`.
    public let deviceUUID: String
}

/// A protocol 4 (FD50) identity advert, decoded. `bound` is the advert's own flag, which FD50
/// firmware does not reliably keep current: the device-info reply is what the session trusts.
public struct TuyaBLEV4AdvertInfo: Equatable, Sendable {
    public let deviceUUID: String
    public let bound: Bool
    /// Frame control byte 1 bit 2: the firmware implements Security V2.
    public let securityV2Supported: Bool
    /// Frame control byte 1 bit 3: Security V2 keys are provisioned (only flags 14/15 are accepted).
    public let securityV2Enabled: Bool
    /// The raw product bytes of the FD50 service data (after the 4-byte record header): the SDK's
    /// `productIdRaw`, which the cloud's bind-status and reset-key calls take as upper-case hex.
    public let productIDRaw: [UInt8]

    public init(deviceUUID: String, bound: Bool, securityV2Supported: Bool, securityV2Enabled: Bool,
                productIDRaw: [UInt8] = []) {
        self.deviceUUID = deviceUUID
        self.bound = bound
        self.securityV2Supported = securityV2Supported
        self.securityV2Enabled = securityV2Enabled
        self.productIDRaw = productIDRaw
    }
}

public enum TuyaBLEUnsupportedReason: Equatable, Sendable {
    /// An FD50 layout that is not a protocol 4 identity record (a beacon, or malformed).
    case newAdvertLayout
    case protocolVersion(UInt8)
    /// A protocol 4 identity whose manufacturer data is compressed.
    case compressedIdentity
}

public enum TuyaBLEAdvertDecoding: Equatable, Sendable {
    case notTuya
    case supported(TuyaBLEAdvertInfo)
    /// A protocol 4 (FD50) identity. Deliberately a separate case from `supported`, so code that
    /// only speaks protocol 3 has to opt in to it (the router does, and connects with protocol 4).
    case protocol4(TuyaBLEV4AdvertInfo)
    /// A valid FD50 identity record whose manufacturer data (the scan response) has not arrived yet.
    case protocol4Incomplete
    case unsupported(TuyaBLEUnsupportedReason)
    /// A201 or FD50 advert whose fields are missing or do not decrypt (stage name only).
    case undecodable(String)
}

public enum TuyaBLEAdvertDecoder {
    static let flagsIndex = 2
    static let versionIndex = 3
    static let ciphertextStart = 8
    static let boundMask: UInt8 = 0x80
    /// Service-data type bytes that carry the product id. ha_tuya_ble accepts only 0, but a live
    /// v3.3 heater (2026-12-09) sends 1, and its id decrypts the same way (md5 of the bytes after it).
    static let productIDServiceDataTypes: Set<UInt8> = [0, 1]

    public static func decode(_ advert: TuyaBLEAdvertisement) -> TuyaBLEAdvertDecoding {
        // FD50 service data takes precedence: a stale A201 record must not be decoded after an
        // FD50 record was rejected.
        if let fd50 = advert.serviceData[TuyaBLEWire.advertServiceUUIDNew] {
            return decodeProtocol4(service: fd50, manufacturer: advert.manufacturerData)
        }
        guard let service = advert.serviceData[TuyaBLEWire.advertServiceUUID] else {
            let heardNew = advert.serviceData[TuyaBLEWire.advertServiceUUIDNew] != nil
                || advert.serviceUUIDs.contains(TuyaBLEWire.advertServiceUUIDNew)
            return heardNew ? .unsupported(.newAdvertLayout) : .notTuya
        }
        guard let mfr = advert.manufacturerData, mfr.count >= 2,
              UInt16(mfr[0]) | UInt16(mfr[1]) << 8 == TuyaBLEWire.manufacturerCompanyID,
              mfr.count > versionIndex else {
            return .undecodable("manufacturer data")
        }
        let version = mfr[versionIndex]
        guard version == TuyaBLEWire.supportedProtocolVersion else { return .unsupported(.protocolVersion(version)) }
        guard service.count > 1, productIDServiceDataTypes.contains(service[0]) else { return .undecodable("service data") }
        let cipher = Array(mfr.dropFirst(ciphertextStart))
        guard !cipher.isEmpty, cipher.count % TuyaBLEWire.blockSize == 0 else { return .undecodable("ciphertext") }
        let key = TuyaBLECrypto.md5(Array(service.dropFirst()))
        guard let plain = try? TuyaBLECrypto.cbc(CCOperation(kCCDecrypt), cipher, key: key, iv: key) else {
            return .undecodable("decrypt")
        }
        // The uuid is ASCII; trailing zero padding is not part of it.
        let trimmed = Array(plain.prefix { $0 != 0 })
        guard !trimmed.isEmpty, let uuid = String(bytes: trimmed, encoding: .utf8) else {
            return .undecodable("uuid text")
        }
        return .supported(TuyaBLEAdvertInfo(bound: mfr[flagsIndex] & boundMask != 0,
                                            protocolVersion: version, deviceUUID: uuid))
    }

    // MARK: - FD50 (protocol 4), after ha_tuya_ble advertisement.py::_decode_v4
    //   service data: [0] high nibble = protocol version (4), 0x08 = bound, 0x01 = identity record;
    //     [1] frame control low byte: 0x04 = Security V2 supported, 0x08 = enabled;
    //     [2] product type (0 id, 1 key), [3] product length (1...16), then the product bytes.
    //   manufacturer data (company id first, as CoreBluetooth reports it): [2..5] header whose
    //     byte 3 bit 0 = compressed identity, [6..<22] AES-CBC of the uuid;
    //     key = md5(the entire FD50 service data), IV = key.

    static let v4VersionShift: UInt8 = 4
    static let v4IdentityBit: UInt8 = 0x01
    static let v4BoundBit: UInt8 = 0x08
    static let v4SecurityV2SupportedBit: UInt8 = 0x04
    static let v4SecurityV2EnabledBit: UInt8 = 0x08
    static let v4ProductTypes: Set<UInt8> = [0, 1]
    static let v4ProductLengthRange = 1...16
    static let v4RecordHeaderSize = 4
    static let v4CompanyIDSize = 2
    /// Manufacturer data after the company id: 4 header bytes and one 16-byte ciphertext block.
    static let v4ManufacturerHeaderSize = 4
    static let v4ManufacturerBodySize = 20
    static let v4CompressedFlagIndex = 3
    static let v4CompressedBit: UInt8 = 0x01

    /// True for a protocol 4 identity record (not a beacon): bit 0 set, a known product type,
    /// a product length of 1...16 and exactly that many product bytes.
    static func isV4IdentityRecord(_ service: [UInt8]) -> Bool {
        guard service.count >= v4RecordHeaderSize, service[0] & v4IdentityBit != 0,
              v4ProductTypes.contains(service[2]), v4ProductLengthRange.contains(Int(service[3])) else { return false }
        return service.count == v4RecordHeaderSize + Int(service[3])
    }

    static func decodeProtocol4(service: [UInt8], manufacturer: [UInt8]?) -> TuyaBLEAdvertDecoding {
        guard let first = service.first else { return .unsupported(.newAdvertLayout) }
        let version = first >> v4VersionShift
        guard version == TuyaBLEWire.protocolVersion4 else { return .unsupported(.protocolVersion(version)) }
        // The service record alone decides beacon / malformed, with or without a scan response.
        guard isV4IdentityRecord(service) else { return .unsupported(.newAdvertLayout) }
        guard let mfr = manufacturer, !mfr.isEmpty else { return .protocol4Incomplete }
        guard mfr.count >= v4CompanyIDSize,
              UInt16(mfr[0]) | UInt16(mfr[1]) << 8 == TuyaBLEWire.manufacturerCompanyID else {
            return .undecodable("manufacturer data")
        }
        let body = Array(mfr.dropFirst(v4CompanyIDSize))
        if body.count > v4CompressedFlagIndex, body[v4CompressedFlagIndex] & v4CompressedBit != 0 {
            return .unsupported(.compressedIdentity)
        }
        guard body.count == v4ManufacturerBodySize else { return .undecodable("manufacturer length") }
        let key = TuyaBLECrypto.md5(service)
        guard let plain = try? TuyaBLECrypto.cbc(CCOperation(kCCDecrypt), Array(body.dropFirst(v4ManufacturerHeaderSize)),
                                                 key: key, iv: key) else { return .undecodable("decrypt") }
        // Trailing zero padding is not part of the uuid; what remains must be printable text.
        var trimmed = plain[...]
        while trimmed.last == 0 { trimmed = trimmed.dropLast() }
        guard !trimmed.isEmpty, let uuid = String(bytes: trimmed, encoding: .utf8),
              uuid.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else {
            return .undecodable("uuid text")
        }
        return .protocol4(TuyaBLEV4AdvertInfo(
            deviceUUID: uuid,
            bound: first & v4BoundBit != 0,
            securityV2Supported: service[1] & v4SecurityV2SupportedBit != 0,
            securityV2Enabled: service[1] & v4SecurityV2EnabledBit != 0,
            productIDRaw: Array(service[v4RecordHeaderSize...])))
    }
}
