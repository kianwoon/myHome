import Foundation

/// Thrown by the parser; carries no input text.
struct TuyaLocalParseError: Error {}

extension TuyaLocalValue {
    /// Parses one JSON document, keeping object member order and telling
    /// `true` from `1`.
    public static func parse(_ bytes: [UInt8]) throws -> TuyaLocalValue {
        var parser = TuyaLocalParser(bytes: bytes)
        return try parser.parseDocument()
    }
}

private struct TuyaLocalParser {
    let bytes: [UInt8]
    var index = 0
    var depth = 0

    // Recursion guard for hostile input; device frames are far smaller.
    private static let maxDepth = 64

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func parseDocument() throws -> TuyaLocalValue {
        let value = try parseValue()
        skipWhitespace()
        guard index == bytes.count else { throw TuyaLocalParseError() }
        return value
    }

    private mutating func skipWhitespace() {
        while index < bytes.count, [0x20, 0x09, 0x0a, 0x0d].contains(bytes[index]) {
            index += 1
        }
    }

    private mutating func parseValue() throws -> TuyaLocalValue {
        skipWhitespace()
        guard index < bytes.count else { throw TuyaLocalParseError() }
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
            throw TuyaLocalParseError()
        }
        index += expected.count
    }

    private mutating func parseObject() throws -> TuyaLocalValue {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { throw TuyaLocalParseError() }
        index += 1
        var object = TuyaLocalObject()
        skipWhitespace()
        if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
            index += 1
            return .object(object)
        }
        while true {
            skipWhitespace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else {
                throw TuyaLocalParseError()
            }
            let key = try parseString()
            skipWhitespace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else {
                throw TuyaLocalParseError()
            }
            index += 1
            object[key] = try parseValue()
            skipWhitespace()
            guard index < bytes.count else { throw TuyaLocalParseError() }
            if bytes[index] == UInt8(ascii: ",") {
                index += 1
            } else if bytes[index] == UInt8(ascii: "}") {
                index += 1
                return .object(object)
            } else {
                throw TuyaLocalParseError()
            }
        }
    }

    private mutating func parseArray() throws -> TuyaLocalValue {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { throw TuyaLocalParseError() }
        index += 1
        var items: [TuyaLocalValue] = []
        skipWhitespace()
        if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
            index += 1
            return .array(items)
        }
        while true {
            items.append(try parseValue())
            skipWhitespace()
            guard index < bytes.count else { throw TuyaLocalParseError() }
            if bytes[index] == UInt8(ascii: ",") {
                index += 1
            } else if bytes[index] == UInt8(ascii: "]") {
                index += 1
                return .array(items)
            } else {
                throw TuyaLocalParseError()
            }
        }
    }

    private mutating func parseNumber() throws -> TuyaLocalValue {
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
        guard index > start else { throw TuyaLocalParseError() }
        let text = String(decoding: bytes[start..<index], as: UTF8.self)
        if !isFloat, let value = Int(text) { return .int(value) }
        guard let value = Double(text), value.isFinite else { throw TuyaLocalParseError() }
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
                throw TuyaLocalParseError()
            default:
                buffer.append(byte)
            }
        }
        throw TuyaLocalParseError()
    }

    private mutating func parseEscape(into buffer: inout [UInt8]) throws {
        guard index < bytes.count else { throw TuyaLocalParseError() }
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
            throw TuyaLocalParseError()
        }
    }

    private mutating func parseHex4() throws -> UInt32 {
        guard index + 4 <= bytes.count,
              let value = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16) else {
            throw TuyaLocalParseError()
        }
        index += 4
        return value
    }
}
