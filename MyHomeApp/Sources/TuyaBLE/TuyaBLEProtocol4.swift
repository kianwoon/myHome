import Foundation

// Protocol 4 (FD50): handshake parameters, GATT pair selection and the report/write codecs.
// Pure (no CoreBluetooth, no radio). Layouts follow ha_tuya_ble (MIT) PROTOCOL_4.md,
// protocol_parse.py (_parse_datapoints_v4, _handle_receive_dp_v4) and protocol_send.py
// (_send_datapoints_v4). A frame that does not match is rejected, never guessed at.

// MARK: - Handshake parameters

/// The device-info variant of the handshake. Firmware differs on what the first (login) frame must
/// say, so both are parameters: the Tuya app announces a 0x20 marker and a 243-byte capacity,
/// the defaults are the 0x40 marker and the 20-byte fragment size. After the device-info reply
/// the reply's own protocol version is the marker of every later frame.
public struct TuyaBLEHandshake: Equatable, Sendable {
    /// First-fragment header byte of the device-info request (`version << 4`, e.g. 0x40 or 0x20).
    public var deviceInfoMarker: UInt8
    /// The two-byte data capacity the device-info payload announces.
    public var deviceInfoCapacity: UInt16

    public init(deviceInfoMarker: UInt8 = TuyaBLEWire.defaultDeviceInfoMarker,
                deviceInfoCapacity: UInt16 = UInt16(TuyaBLEWire.fragmentSize)) {
        self.deviceInfoMarker = deviceInfoMarker
        self.deviceInfoCapacity = deviceInfoCapacity
    }

    /// The marker must be `version << 4` with a non-zero version.
    func validate() throws {
        guard deviceInfoMarker & TuyaBLEWire.headerMarkerLowMask == 0, deviceInfoMarker != 0 else {
            throw TuyaBLEError.invalidValue("device-info marker")
        }
    }

    /// `TuyaBLEWire.fragment` shifts a version into the marker, so convert the marker back once.
    var deviceInfoHeaderVersion: UInt8 { deviceInfoMarker >> TuyaBLEWire.headerMarkerVersionShift }

    var deviceInfoPayload: [UInt8] { TuyaBLEMessageCodec.be16(deviceInfoCapacity) }
}

// MARK: - GATT pair selection

public enum TuyaBLEGATTPairKind: String, Equatable, Sendable {
    case classic
    case fd50
}

public struct TuyaBLEGATTPair: Equatable, Sendable {
    public let kind: TuyaBLEGATTPairKind
    /// Upper-case characteristic UUID strings as CoreBluetooth prints them.
    public let notify: String
    public let write: String
}

public enum TuyaBLEGATT {
    /// Protocol 4 uses the FD50 pair, but only when the device offers both characteristics;
    /// otherwise (and always for other protocols) the classic 2B10/2B11 pair.
    /// `offered` holds the upper-case UUIDs of every characteristic the device exposes.
    public static func select(protocolVersion: UInt8, offered: Set<String>) -> TuyaBLEGATTPair {
        if protocolVersion == TuyaBLEWire.protocolVersion4,
           offered.contains(TuyaBLEWire.fd50NotifyCharacteristic),
           offered.contains(TuyaBLEWire.fd50WriteCharacteristic) {
            return TuyaBLEGATTPair(kind: .fd50, notify: TuyaBLEWire.fd50NotifyCharacteristic,
                                   write: TuyaBLEWire.fd50WriteCharacteristic)
        }
        return TuyaBLEGATTPair(kind: .classic, notify: TuyaBLEWire.notifyCharacteristic,
                               write: TuyaBLEWire.writeCharacteristic)
    }
}

/// One characteristic as listed by the probe's `gatt` mode.
public struct TuyaBLEGATTCharacteristicInfo: Equatable, Sendable {
    public let uuid: String
    public let properties: [String]
    public init(uuid: String, properties: [String]) {
        self.uuid = uuid
        self.properties = properties
    }
}

public struct TuyaBLEGATTServiceInfo: Equatable, Sendable {
    public let uuid: String
    public let characteristics: [TuyaBLEGATTCharacteristicInfo]
    public init(uuid: String, characteristics: [TuyaBLEGATTCharacteristicInfo]) {
        self.uuid = uuid
        self.characteristics = characteristics
    }
}

// MARK: - Report and write codecs

/// A decoded 0x8006/0x8007 report. `header` is kept for the acknowledgement.
struct TuyaBLEV4Report: Equatable {
    let header: [UInt8]
    let dataPoints: [TuyaBLEDataPoint]

    /// Bit 7 of the type byte: the device wants no acknowledgement.
    var needsAck: Bool { header[TuyaBLEV4Codec.reportTypeIndex] & TuyaBLEV4Codec.noAckBit == 0 }

    /// The 7-byte header followed by a status byte 0 (any other length is ignored by the firmware).
    var ack: [UInt8] { header + [TuyaBLEV4Codec.ackSuccess] }
}

enum TuyaBLEV4Codec {
    /// version (1), report sequence u32 BE (4), type (1), mode (1).
    static let reportHeaderSize = 7
    static let reportVersion: UInt8 = 0
    static let reportTypeIndex = 5
    static let noAckBit: UInt8 = 0x80
    static let ackSuccess: UInt8 = 0
    /// dp id (1), dp type (1), length u16 BE (2).
    static let dpHeaderSize = 4
    /// A write is version (1) + sequence u32 BE (4), then the records.
    static let writeHeaderSize = 5
    /// The write response echoes the 5-byte header and adds a result byte.
    static let writeResponseSize = 6
    static let writeVersion: UInt8 = 0
    static let maxRecordLength = Int(UInt16.max)

    /// Widths a typed value may take on the v4 wire (raw and string are any length).
    static func allowedWidths(_ type: TuyaBLEDPType) -> Set<Int>? {
        switch type {
        case .bool, .enum: return [1]
        case .value, .bitmap: return [1, 2, 4]
        case .raw, .string: return nil
        }
    }

    /// Parses a report. Every entry is decoded before anything is returned, and an empty list,
    /// a bad version, a bad width or trailing bytes reject the whole report.
    static func parseReport(_ payload: [UInt8], timed: Bool) throws -> TuyaBLEV4Report {
        guard payload.count >= reportHeaderSize else { throw TuyaBLEError.badFrame("v4 report header") }
        guard payload[0] == reportVersion else { throw TuyaBLEError.badFrame("v4 report version") }
        var start = reportHeaderSize
        if timed { start = try TuyaBLEReportTime.end(of: payload, at: reportHeaderSize) }
        let entries = try decodeDataPoints(payload, from: start)
        return TuyaBLEV4Report(header: Array(payload[0..<reportHeaderSize]), dataPoints: entries)
    }

    static func decodeDataPoints(_ bytes: [UInt8], from start: Int) throws -> [TuyaBLEDataPoint] {
        var out: [TuyaBLEDataPoint] = []
        var position = start
        while position < bytes.count {
            guard bytes.count - position >= dpHeaderSize else { throw TuyaBLEError.badFrame("v4 data point header") }
            guard let type = TuyaBLEDPType(rawValue: bytes[position + 1]) else { throw TuyaBLEError.badFrame("v4 data point type") }
            let length = Int(bytes[position + 2]) << 8 | Int(bytes[position + 3])
            let id = bytes[position]
            position += dpHeaderSize
            guard position + length <= bytes.count else { throw TuyaBLEError.badFrame("v4 data point length") }
            if let widths = allowedWidths(type), !widths.contains(length) { throw TuyaBLEError.badFrame("v4 data point width") }
            out.append(TuyaBLEDataPoint(id: id, value: try TuyaBLEDPCodec.decodeValue(type, Array(bytes[position..<(position + length)]))))
            position += length
        }
        guard !out.isEmpty else { throw TuyaBLEError.badFrame("v4 report without data points") }
        return out
    }

    /// 0x0027 payload: version 0, `seq` u32 BE, then id, type, length u16 BE, value for each DP.
    static func encodeWrite(seq: UInt32, _ dataPoints: [TuyaBLEDataPoint]) throws -> [UInt8] {
        var out: [UInt8] = [writeVersion] + TuyaBLEMessageCodec.be32(seq)
        for dp in dataPoints {
            let bytes = try TuyaBLEDPCodec.valueBytes(dp.value)
            if let widths = allowedWidths(dp.type), !widths.contains(bytes.count) { throw TuyaBLEError.invalidValue("value width") }
            guard bytes.count <= maxRecordLength else { throw TuyaBLEError.invalidValue("value too long") }
            out += [dp.id, dp.type.rawValue] + TuyaBLEMessageCodec.be16(UInt16(bytes.count)) + bytes
        }
        guard out.count <= TuyaBLEWire.maxPayloadLength else { throw TuyaBLEError.invalidValue("payload length") }
        return out
    }

    /// Validates a 0x0027 response: six bytes, the echoed header, and a zero result.
    static func checkWriteResponse(_ payload: [UInt8], header: [UInt8]) throws {
        guard payload.count == writeResponseSize else { throw TuyaBLEError.badFrame("v4 write response") }
        guard Array(payload[0..<writeHeaderSize]) == header else { throw TuyaBLEError.badFrame("v4 write header echo") }
        let result = payload[writeHeaderSize]
        guard result == 0 else { throw TuyaBLEError.writeRejected(result) }
    }
}
