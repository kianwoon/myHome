// The identity fields of a Zengge/Briturn advert (docs/briturn-add-device.md section 4.1), read from
// the whole manufacturer-data blob CoreBluetooth hands over (company id bytes first). Offsets are
// the Android app's; they have not been confirmed against a live Briturn advert, so the raw bytes
// are kept for the add log.

import Foundation

public struct BLEAdvertInfo: Equatable, Sendable {
    /// Byte 0 (the low company-id byte): `sta`; 255 = OTA mode. Its "new light" values are unconfirmed.
    public let sta: Int
    /// Bytes 1-2 big-endian (0x5A..): the manufacturer id the add modes depend on.
    public let manufacturerID: Int
    public let bleVersion: Int
    /// Bytes 4-9 as 12 lowercase hex digits.
    public let mac: String
    public let productID: Int
    /// Byte 12, with the high bits from byte 14 when `bleVersion` >= 6.
    public let firmwareVersion: Int
    public let ledVersion: Int
    /// Byte 14 & 3 when `bleVersion` >= 5.
    public let checkKeyFlag: Int?
    /// Public broadcast bytes (no secrets), for the log.
    public let rawHex: String

    /// Smallest blob that carries the fields above.
    static let minimumLength = 14
    /// First byte of the manufacturer id (the high company-id byte) of Zengge adverts: 0x5A or 0x5B.
    static let manufacturerHighBytes: Set<UInt8> = [0x5A, 0x5B]

    public static func parse(_ data: Data) -> BLEAdvertInfo? {
        let b = [UInt8](data)
        guard b.count >= minimumLength, manufacturerHighBytes.contains(b[1]) else { return nil }
        let bleVersion = Int(b[3])
        var firmware = Int(b[12])
        if bleVersion >= 6, b.count > 14 { firmware = (Int(b[14] >> 2) << 8) | Int(b[12]) }
        return BLEAdvertInfo(
            sta: Int(b[0]), manufacturerID: Int(b[1]) << 8 | Int(b[2]), bleVersion: bleVersion,
            mac: b[4...9].map { String(format: "%02x", $0) }.joined(),
            productID: Int(b[10]) << 8 | Int(b[11]), firmwareVersion: firmware, ledVersion: Int(b[13]),
            checkKeyFlag: bleVersion >= 5 && b.count > 14 ? Int(b[14] & 0x03) : nil,
            rawHex: b.map { String(format: "%02x", $0) }.joined())
    }

    /// "AA:BB:..." form of `mac`.
    public var macWithColons: String {
        stride(from: 0, to: mac.count, by: 2).map { index in
            let start = mac.index(mac.startIndex, offsetBy: index)
            return String(mac[start..<mac.index(start, offsetBy: 2)]).uppercased()
        }.joined(separator: ":")
    }

    /// Non-secret one-line description for the log.
    public var summary: String {
        "sta=\(sta) mfr=0x\(String(manufacturerID, radix: 16)) bleVer=\(bleVersion) product=\(productID) fw=\(firmwareVersion) led=\(ledVersion) checkKeyFlag=\(checkKeyFlag.map(String.init) ?? "-") mac=\(mac) raw=\(rawHex)"
    }
}
