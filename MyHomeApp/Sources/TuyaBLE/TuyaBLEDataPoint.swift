import Foundation

// Data points (DPs): id, type, length-prefixed value. Encoding and decoding follow
// ha_tuya_ble (MIT) _get_value / _parse_datapoints_v3. Pure.

public enum TuyaBLEDPType: UInt8, Sendable {
    case raw = 0, bool = 1, value = 2, string = 3, `enum` = 4, bitmap = 5
}

public enum TuyaBLEDPValue: Equatable, Sendable {
    case raw([UInt8])
    case bool(Bool)
    /// 32-bit signed big-endian on the wire.
    case value(Int)
    case string(String)
    /// Unsigned; sent in the smallest of 1, 2 or 4 bytes.
    case `enum`(Int)
    case bitmap([UInt8])

    public var type: TuyaBLEDPType {
        switch self {
        case .raw: return .raw
        case .bool: return .bool
        case .value: return .value
        case .string: return .string
        case .enum: return .enum
        case .bitmap: return .bitmap
        }
    }

    /// Builds a value from a JSON scalar. `type` is the type the device itself reported
    /// for this DP, which is the only reliable source (JSON cannot tell value from enum);
    /// when nil the type is inferred from the JSON kind (bool, number -> value, string).
    public init(json: Any, type: TuyaBLEDPType?) throws {
        let resolved = type ?? Self.inferType(json)
        switch resolved {
        case .bool:
            guard let flag = Self.asBool(json) else { throw TuyaBLEError.invalidValue("bool expected") }
            self = .bool(flag)
        case .value, .enum:
            guard let number = Self.asInt(json) else { throw TuyaBLEError.invalidValue("integer expected") }
            if resolved == .enum {
                guard number >= 0 else { throw TuyaBLEError.invalidValue("enum must not be negative") }
                self = .enum(number)
            } else {
                guard number >= Int(Int32.min), number <= Int(Int32.max) else {
                    throw TuyaBLEError.invalidValue("value out of 32-bit range")
                }
                self = .value(number)
            }
        case .string:
            guard let text = json as? String else { throw TuyaBLEError.invalidValue("string expected") }
            self = .string(text)
        case .raw, .bitmap:
            guard let text = json as? String, let bytes = Self.hexBytes(text) else {
                throw TuyaBLEError.invalidValue("hex string expected")
            }
            self = resolved == .raw ? .raw(bytes) : .bitmap(bytes)
        }
    }

    private static func inferType(_ json: Any) -> TuyaBLEDPType {
        if json is String { return .string }
        // NSNumber(1) also casts to Bool, so only a genuine boolean counts as one.
        if let number = json as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool }
        return .value
    }

    private static func asBool(_ json: Any) -> Bool? {
        if let flag = json as? Bool { return flag }
        if let number = json as? NSNumber { return number.intValue != 0 }
        return nil
    }

    private static func asInt(_ json: Any) -> Int? {
        if let number = json as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.intValue }
        return json as? Int
    }

    private static func hexBytes(_ text: String) -> [UInt8]? {
        let chars = Array(text.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        var index = 0
        while index < chars.count {
            guard let high = Self.nibble(chars[index]), let low = Self.nibble(chars[index + 1]) else { return nil }
            out.append(high << 4 | low)
            index += 2
        }
        return out
    }

    private static func nibble(_ char: UInt8) -> UInt8? {
        switch char {
        case 48...57: return char - 48
        case 97...102: return char - 87
        case 65...70: return char - 55
        default: return nil
        }
    }
}

public struct TuyaBLEDataPoint: Equatable, Sendable {
    public let id: UInt8
    public let value: TuyaBLEDPValue
    public var type: TuyaBLEDPType { value.type }

    public init(id: UInt8, value: TuyaBLEDPValue) {
        self.id = id
        self.value = value
    }
}

public enum TuyaBLEDPCodec {
    /// Bytes of one DP header: id, type, length.
    static let headerSize = 3

    public static func valueBytes(_ value: TuyaBLEDPValue) throws -> [UInt8] {
        switch value {
        case .raw(let bytes), .bitmap(let bytes): return bytes
        case .bool(let flag): return [flag ? 1 : 0]
        case .value(let number):
            guard number >= Int(Int32.min), number <= Int(Int32.max) else {
                throw TuyaBLEError.invalidValue("value out of 32-bit range")
            }
            return TuyaBLEMessageCodec.be32(UInt32(bitPattern: Int32(number)))
        case .enum(let number):
            guard number >= 0, number <= Int(UInt32.max) else { throw TuyaBLEError.invalidValue("enum out of range") }
            if number > 0xFFFF { return TuyaBLEMessageCodec.be32(UInt32(number)) }
            if number > 0xFF { return TuyaBLEMessageCodec.be16(UInt16(number)) }
            return [UInt8(number)]
        case .string(let text): return Array(text.utf8)
        }
    }

    /// SEND_DPS payload: for each DP, id, type, length, value bytes.
    public static func encode(_ dataPoints: [TuyaBLEDataPoint]) throws -> [UInt8] {
        var out: [UInt8] = []
        for dp in dataPoints {
            let bytes = try valueBytes(dp.value)
            guard bytes.count <= Int(UInt8.max) else { throw TuyaBLEError.invalidValue("value too long") }
            out += [dp.id, dp.type.rawValue, UInt8(bytes.count)] + bytes
        }
        return out
    }

    /// Decodes DPs from `start` to the end of `bytes`. Truncated or unknown-type entries throw.
    public static func decode(_ bytes: [UInt8], from start: Int = 0) throws -> [TuyaBLEDataPoint] {
        var out: [TuyaBLEDataPoint] = []
        var position = start
        while position < bytes.count {
            guard bytes.count - position >= headerSize else { throw TuyaBLEError.badFrame("data point header") }
            let id = bytes[position]
            guard let type = TuyaBLEDPType(rawValue: bytes[position + 1]) else {
                throw TuyaBLEError.badFrame("data point type")
            }
            let length = Int(bytes[position + 2])
            position += headerSize
            guard position + length <= bytes.count else { throw TuyaBLEError.badFrame("data point length") }
            let raw = Array(bytes[position..<(position + length)])
            position += length
            out.append(TuyaBLEDataPoint(id: id, value: try decodeValue(type, raw)))
        }
        return out
    }

    private static func decodeValue(_ type: TuyaBLEDPType, _ raw: [UInt8]) throws -> TuyaBLEDPValue {
        switch type {
        case .raw: return .raw(raw)
        case .bitmap: return .bitmap(raw)
        case .bool: return .bool(raw.contains { $0 != 0 })
        case .value:
            // Big-endian two's complement of however many bytes the device sent.
            guard raw.count <= 4 else { throw TuyaBLEError.badFrame("value width") }
            var number = 0
            for byte in raw { number = number << 8 | Int(byte) }
            if let first = raw.first, first & 0x80 != 0 { number -= 1 << (8 * raw.count) }
            return .value(number)
        case .enum:
            guard raw.count <= 4 else { throw TuyaBLEError.badFrame("enum width") }
            return .enum(raw.reduce(0) { $0 << 8 | Int($1) })
        case .string:
            guard let text = String(bytes: raw, encoding: .utf8) else { throw TuyaBLEError.badFrame("string encoding") }
            return .string(text)
        }
    }
}
