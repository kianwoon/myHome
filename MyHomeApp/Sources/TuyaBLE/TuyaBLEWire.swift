import Foundation

// Tuya BLE wire format: GATT identifiers, command codes, CRC16, varints and the
// fragment framing. Pure (no CoreBluetooth). Behaviour follows the MIT-licensed
// ha_tuya_ble (github.com/PlusPlus-ua/ha_tuya_ble, tuya_ble/tuya_ble.py and
// const.py) and a hardware-proven November probe of a protocol 3.3 heater.

/// Wire constants. These are the protocol, not tunables.
public enum TuyaBLEWire {
    /// GATT service and characteristics used after connecting.
    public static let gattService = "1910"
    public static let notifyCharacteristic = "2B10"
    public static let writeCharacteristic = "2B11"
    /// Advertised 16-bit service-data UUIDs: A201 is the classic (v3) layout,
    /// FD50 is the protocol 4 layout.
    public static let advertServiceUUID = "A201"
    public static let advertServiceUUIDNew = "FD50"
    /// Company id 0x07D0 leads the manufacturer data CoreBluetooth reports.
    public static let manufacturerCompanyID: UInt16 = 0x07D0
    /// Bytes per GATT write/notification fragment (ha_tuya_ble GATT_MTU). Deliberately
    /// not the negotiated write length: both references use this constant.
    public static let fragmentSize = 20
    public static let securityFlagLogin: UInt8 = 4
    public static let securityFlagSession: UInt8 = 5
    /// Security V2 (keys include the cloud sec_key): device-info login and session flags.
    public static let securityFlagLoginV2: UInt8 = 14
    public static let securityFlagSessionV2: UInt8 = 15
    /// Activation of an unbound Security V2 device: DEVICE_INFO login flag (key and IV from the
    /// cloud) and session flag (key = md5(login key + srand)).
    public static let securityFlagActivationInfo: UInt8 = 11
    public static let securityFlagActivationSession: UInt8 = 12
    /// Release (code 20, SDK `ResetDeviceManager.sendUnBindCmd`) of a device whose advert announces
    /// Security V2 supported and enabled: flag 16, key = the cloud's `resetKey`, IV = its `random`,
    /// header version 2 on 20-byte fragments.
    public static let securityFlagRelease: UInt8 = 16
    public static let releaseHeaderVersion: UInt8 = 2
    /// The protocol version of the classic (A201, 2B10/2B11) layout.
    public static let supportedProtocolVersion: UInt8 = 3
    /// Protocol 4 (FD50 layout).
    public static let protocolVersion4: UInt8 = 4
    /// Protocol 4 GATT pair (FD50 firmware tables); used only when the device offers both.
    public static let fd50NotifyCharacteristic = "00000002-0000-1001-8001-00805F9B07D0"
    public static let fd50WriteCharacteristic = "00000001-0000-1001-8001-00805F9B07D0"
    /// The first fragment's header byte is `version << 4`; the low nibble must stay clear.
    public static let headerMarkerVersionShift: UInt8 = 4
    public static let headerMarkerLowMask: UInt8 = 0x0F
    /// Protocol 4 frame header marker of a device-info request by default (0x40).
    public static let defaultDeviceInfoMarker: UInt8 = protocolVersion4 << headerMarkerVersionShift
    public static let messageHeaderSize = 12
    public static let blockSize = 16
    public static let maxVarintBytes = 5
    /// The message payload length is a 16-bit field.
    public static let maxPayloadLength = Int(UInt16.max)
    /// Largest sealed body: flag + IV + the zero-padded (header + payload + CRC16) ciphertext.
    public static let maxBodyLength: Int = {
        let crcSize = 2
        let raw = messageHeaderSize + maxPayloadLength + crcSize
        let padded = (raw + blockSize - 1) / blockSize * blockSize
        return 1 + blockSize + padded
    }()

    // MARK: - CRC16 (Modbus: init 0xFFFF, reflected polynomial 0xA001)

    public static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                let carry = crc & 1
                crc >>= 1
                if carry != 0 { crc ^= 0xA001 }
            }
        }
        return crc
    }

    // MARK: - Varint (7 bits per byte, little-endian groups, high bit = more)

    public static func packVarint(_ value: Int) -> [UInt8] {
        var value = value
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            out.append(byte)
        } while value != 0
        return out
    }

    /// Reads a varint at `position` and advances it. At most `maxVarintBytes` bytes.
    public static func readVarint(_ bytes: [UInt8], at position: inout Int) throws -> Int {
        var result = 0
        var count = 0
        while true {
            guard count < maxVarintBytes, position < bytes.count else {
                throw TuyaBLEError.badFrame("varint")
            }
            let byte = bytes[position]
            result |= Int(byte & 0x7F) << (count * 7)
            position += 1
            count += 1
            if byte & 0x80 == 0 { return result }
        }
    }

    // MARK: - Fragmentation

    /// Splits an encrypted body (security flag + IV + ciphertext) into GATT fragments.
    /// Fragment 0 carries: varint(0), varint(total length), `protocolVersion << 4`, data.
    /// Later fragments carry: varint(n), data. Each fragment is at most `fragmentSize`.
    public static func fragment(_ body: [UInt8], protocolVersion: UInt8,
                                fragmentSize: Int = TuyaBLEWire.fragmentSize) -> [[UInt8]] {
        var fragments: [[UInt8]] = []
        var position = 0
        var number = 0
        while position < body.count {
            var packet = packVarint(number)
            if number == 0 {
                packet += packVarint(body.count)
                packet.append(protocolVersion << 4)
            }
            let take = min(max(fragmentSize - packet.count, 1), body.count - position)
            packet += body[position..<(position + take)]
            fragments.append(packet)
            position += take
            number += 1
        }
        return fragments
    }
}

/// A fully reassembled notification body plus the protocol version its header carried.
public struct TuyaBLEFrame: Equatable, Sendable {
    public let protocolVersion: UInt8
    /// Security flag, 16-byte IV, ciphertext.
    public let body: [UInt8]
}

/// Reassembles notification fragments. One instance per connection.
/// Strict like ha_tuya_ble: an out-of-order fragment drops the partial frame, and a
/// frame longer than its declared length is an error.
public struct TuyaBLEReassembler: Sendable {
    private var buffer: [UInt8] = []
    private var expectedLength = 0
    private var expectedNumber = 0
    private var protocolVersion: UInt8 = 0

    public init() {}

    private mutating func reset() {
        buffer = []
        expectedLength = 0
        expectedNumber = 0
    }

    /// Feeds one fragment. Returns the frame once its declared length has arrived.
    public mutating func feed(_ fragment: [UInt8]) throws -> TuyaBLEFrame? {
        var position = 0
        let number: Int
        do { number = try TuyaBLEWire.readVarint(fragment, at: &position) } catch { reset(); throw error }
        if number < expectedNumber { reset() }
        guard number == expectedNumber else {
            reset()
            throw TuyaBLEError.badFrame("fragment order")
        }
        if number == 0 {
            buffer = []
            do { expectedLength = try TuyaBLEWire.readVarint(fragment, at: &position) } catch { reset(); throw error }
            guard expectedLength <= TuyaBLEWire.maxBodyLength else { reset(); throw TuyaBLEError.badFrame("declared length") }
            guard position < fragment.count else { reset(); throw TuyaBLEError.badFrame("fragment header") }
            protocolVersion = fragment[position] >> 4
            position += 1
        }
        buffer += fragment[position...]
        expectedNumber += 1
        if buffer.count > expectedLength {
            reset()
            throw TuyaBLEError.badFrame("frame longer than declared")
        }
        guard buffer.count == expectedLength else { return nil }
        let frame = TuyaBLEFrame(protocolVersion: protocolVersion, body: buffer)
        reset()
        return frame
    }
}
