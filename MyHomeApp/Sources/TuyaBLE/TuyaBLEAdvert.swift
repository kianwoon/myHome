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
// FD50 adverts and protocol versions other than 3 are reported, never guessed at.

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

public enum TuyaBLEUnsupportedReason: Equatable, Sendable {
    /// FD50 service-data layout.
    case newAdvertLayout
    case protocolVersion(UInt8)
}

public enum TuyaBLEAdvertDecoding: Equatable, Sendable {
    case notTuya
    case supported(TuyaBLEAdvertInfo)
    case unsupported(TuyaBLEUnsupportedReason)
    /// A201 advert whose fields are missing or do not decrypt (stage name only).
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
}
