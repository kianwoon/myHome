import Foundation

// Compact serialiser and order-preserving parser for TuyaJSON.
//
// The serialiser matches Python json.dumps(value, separators=(",", ":")) with
// ensure_ascii=True: members in insertion order, "/" unescaped, every scalar
// outside 0x20...0x7e written as a lowercase \uXXXX escape (astral planes as
// surrogate pairs). The exact bytes it returns are what gets signed and sent.

extension TuyaJSON {
    /// Compact, ASCII-only serialisation. Non-finite doubles become null.
    public func compactString() -> String {
        var output = ""
        write(to: &output)
        return output
    }

    private func write(to output: inout String) {
        switch self {
        case .null:
            output += "null"
        case .bool(let value):
            output += value ? "true" : "false"
        case .int(let value):
            output += String(value)
        case .double(let value):
            output += value.isFinite ? String(value) : "null"
        case .string(let value):
            Self.writeString(value, to: &output)
        case .array(let items):
            output += "["
            for (index, item) in items.enumerated() {
                if index > 0 { output += "," }
                item.write(to: &output)
            }
            output += "]"
        case .object(let object):
            output += "{"
            for (index, member) in object.members.enumerated() {
                if index > 0 { output += "," }
                Self.writeString(member.key, to: &output)
                output += ":"
                member.value.write(to: &output)
            }
            output += "}"
        }
    }

    private static func writeString(_ value: String, to output: inout String) {
        output += "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: output += "\\\""
            case 0x5c: output += "\\\\"
            case 0x0a: output += "\\n"
            case 0x0d: output += "\\r"
            case 0x09: output += "\\t"
            case 0x08: output += "\\b"
            case 0x0c: output += "\\f"
            case 0x20...0x7e: output.unicodeScalars.append(scalar)
            case 0x10000...:
                let offset = scalar.value - 0x10000
                appendEscape(0xd800 + (offset >> 10), to: &output)
                appendEscape(0xdc00 + (offset & 0x3ff), to: &output)
            default: appendEscape(scalar.value, to: &output)
            }
        }
        output += "\""
    }

    private static func appendEscape(_ unit: UInt32, to output: inout String) {
        let hex = String(unit, radix: 16)
        output += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
    }
}

/// Thrown by the parser; carries no input text.
public struct TuyaJSONParseError: Error, Sendable {}

extension TuyaJSON {
    /// Parses one JSON document, keeping object member order.
    public static func parse(_ data: Data) throws -> TuyaJSON {
        var parser = TuyaJSONParser(bytes: [UInt8](data))
        return try parser.parseDocument()
    }

    public static func parse(_ text: String) throws -> TuyaJSON {
        try parse(Data(text.utf8))
    }
}

private struct TuyaJSONParser {
    let bytes: [UInt8]
    var index = 0
    var depth = 0

    private static let maxDepth = 256

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func parseDocument() throws -> TuyaJSON {
        let value = try parseValue()
        skipWhitespace()
        guard index == bytes.count else { throw TuyaJSONParseError() }
        return value
    }

    private mutating func skipWhitespace() {
        while index < bytes.count, [0x20, 0x09, 0x0a, 0x0d].contains(bytes[index]) {
            index += 1
        }
    }

    private mutating func parseValue() throws -> TuyaJSON {
        skipWhitespace()
        guard index < bytes.count else { throw TuyaJSONParseError() }
        switch bytes[index] {
        case UInt8(ascii: "{"): return try parseObject()
        case UInt8(ascii: "["): return try parseArray()
        case UInt8(ascii: "\""): return .string(try parseString())
        case UInt8(ascii: "t"): try expect("true"); return .bool(true)
        case UInt8(ascii: "f"): try expect("false"); return .bool(false)
        case UInt8(ascii: "n"): try expect("null"); return .null
        default: return try parseNumber()
        }
    }

    private mutating func expect(_ literal: String) throws {
        let expected = Array(literal.utf8)
        guard index + expected.count <= bytes.count,
              Array(bytes[index..<index + expected.count]) == expected else {
            throw TuyaJSONParseError()
        }
        index += expected.count
    }

    private mutating func parseObject() throws -> TuyaJSON {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { throw TuyaJSONParseError() }
        index += 1
        var object = TuyaJSONObject()
        skipWhitespace()
        if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
            index += 1
            return .object(object)
        }
        while true {
            skipWhitespace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else {
                throw TuyaJSONParseError()
            }
            let key = try parseString()
            skipWhitespace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else {
                throw TuyaJSONParseError()
            }
            index += 1
            object[key] = try parseValue()
            skipWhitespace()
            guard index < bytes.count else { throw TuyaJSONParseError() }
            if bytes[index] == UInt8(ascii: ",") {
                index += 1
            } else if bytes[index] == UInt8(ascii: "}") {
                index += 1
                return .object(object)
            } else {
                throw TuyaJSONParseError()
            }
        }
    }

    private mutating func parseArray() throws -> TuyaJSON {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { throw TuyaJSONParseError() }
        index += 1
        var items: [TuyaJSON] = []
        skipWhitespace()
        if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
            index += 1
            return .array(items)
        }
        while true {
            items.append(try parseValue())
            skipWhitespace()
            guard index < bytes.count else { throw TuyaJSONParseError() }
            if bytes[index] == UInt8(ascii: ",") {
                index += 1
            } else if bytes[index] == UInt8(ascii: "]") {
                index += 1
                return .array(items)
            } else {
                throw TuyaJSONParseError()
            }
        }
    }

    private mutating func parseNumber() throws -> TuyaJSON {
        let start = index
        var isFloat = false
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: ".") || byte == UInt8(ascii: "e") || byte == UInt8(ascii: "E") {
                isFloat = true
            } else if !(byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
                        || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "+")) {
                break
            }
            index += 1
        }
        guard index > start else { throw TuyaJSONParseError() }
        let text = String(decoding: bytes[start..<index], as: UTF8.self)
        if !isFloat, let value = Int(text) { return .int(value) }
        guard let value = Double(text), value.isFinite else { throw TuyaJSONParseError() }
        return .double(value)
    }

    private mutating func parseString() throws -> String {
        index += 1
        var buffer: [UInt8] = []
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            switch byte {
            case UInt8(ascii: "\""):
                return String(decoding: buffer, as: UTF8.self)
            case UInt8(ascii: "\\"):
                try parseEscape(into: &buffer)
            case 0..<0x20:
                throw TuyaJSONParseError()
            default:
                buffer.append(byte)
            }
        }
        throw TuyaJSONParseError()
    }

    private mutating func parseEscape(into buffer: inout [UInt8]) throws {
        guard index < bytes.count else { throw TuyaJSONParseError() }
        let code = bytes[index]
        index += 1
        switch code {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): buffer.append(code)
        case UInt8(ascii: "b"): buffer.append(0x08)
        case UInt8(ascii: "f"): buffer.append(0x0c)
        case UInt8(ascii: "n"): buffer.append(0x0a)
        case UInt8(ascii: "r"): buffer.append(0x0d)
        case UInt8(ascii: "t"): buffer.append(0x09)
        case UInt8(ascii: "u"):
            var unit = try parseHex4()
            if unit >= 0xd800 && unit < 0xdc00,
               index + 1 < bytes.count,
               bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") {
                let saved = index
                index += 2
                let low = try parseHex4()
                if low >= 0xdc00 && low < 0xe000 {
                    unit = 0x10000 + ((unit - 0xd800) << 10) + (low - 0xdc00)
                } else {
                    index = saved
                }
            }
            let scalar = Unicode.Scalar(unit) ?? "\u{fffd}"
            buffer.append(contentsOf: Array(String(Character(scalar)).utf8))
        default:
            throw TuyaJSONParseError()
        }
    }

    private mutating func parseHex4() throws -> UInt32 {
        guard index + 4 <= bytes.count,
              let value = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16) else {
            throw TuyaJSONParseError()
        }
        index += 4
        return value
    }
}
