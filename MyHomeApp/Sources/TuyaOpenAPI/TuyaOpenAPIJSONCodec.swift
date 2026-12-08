import Foundation

/// Raised by the parser; carries no input text (a reply may hold a token).
struct OAJSONParseError: Error {}

extension OAJSON {
    /// Parses a JSON document, preserving object key order.
    public static func parse(_ data: Data) throws -> OAJSON {
        var parser = OAJSONParser(bytes: [UInt8](data))
        return try parser.parseDocument()
    }

    /// Serialises like Python's `json.dumps(value)` defaults: ", " and ": "
    /// separators, non-ASCII escaped as \uXXXX (surrogate pairs above the BMP).
    public func pythonDumps() -> String {
        var out = ""
        write(into: &out)
        return out
    }

    private func write(into out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .int(let value): out += String(value)
        case .double(let value): out += OAJSON.formatDouble(value)
        case .string(let value): OAJSON.writeString(value, into: &out)
        case .array(let items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += ", " }
                item.write(into: &out)
            }
            out += "]"
        case .object(let object):
            out += "{"
            for (index, pair) in object.pairs.enumerated() {
                if index > 0 { out += ", " }
                OAJSON.writeString(pair.key, into: &out)
                out += ": "
                pair.value.write(into: &out)
            }
            out += "}"
        }
    }

    private static func formatDouble(_ value: Double) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
        return value.description
    }

    private static func writeString(_ text: String, into out: inout String) {
        out += "\""
        for unit in text.utf16 {
            switch unit {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x20..<0x7F: out.unicodeScalars.append(Unicode.Scalar(unit)!)
            default: out += String(format: "\\u%04x", UInt32(unit))
            }
        }
        out += "\""
    }

    /// Python's `repr()` of a str, as `"%r"` formatting shows it in tinytuya's messages.
    public static func pythonRepr(string text: String) -> String {
        reprBody(Array(text.unicodeScalars.map { $0.value }), prefix: "") { scalar in
            scalar >= 0x80 && scalar != 0x85 && scalar != 0xA0 && scalar != 0xAD ? Unicode.Scalar(scalar).map { String($0) } : nil
        }
    }

    /// Python's `repr()` of a bytes object (`b'...'`).
    public static func pythonRepr(bytes: Data) -> String {
        reprBody(bytes.map { UInt32($0) }, prefix: "b") { _ in nil }
    }

    private static func reprBody(_ units: [UInt32], prefix: String, passthrough: (UInt32) -> String?) -> String {
        let quote: UInt32 = units.contains(0x27) && !units.contains(0x22) ? 0x22 : 0x27
        var out = prefix + String(Unicode.Scalar(quote)!)
        for unit in units {
            switch unit {
            case quote, 0x5C: out += "\\" + String(Unicode.Scalar(unit)!)
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x20..<0x7F: out += String(Unicode.Scalar(unit)!)
            default:
                if let kept = passthrough(unit) { out += kept } else { out += String(format: "\\x%02x", unit) }
            }
        }
        return out + String(Unicode.Scalar(quote)!)
    }
}

struct OAJSONParser {
    let bytes: [UInt8]
    var index = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func parseDocument() throws -> OAJSON {
        let value = try parseValue()
        skipSpace()
        guard index == bytes.count else { throw OAJSONParseError() }
        return value
    }

    private mutating func skipSpace() {
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
    }

    private mutating func parseValue() throws -> OAJSON {
        skipSpace()
        guard index < bytes.count else { throw OAJSONParseError() }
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

    private mutating func expect(_ word: String) throws {
        let letters = Array(word.utf8)
        guard index + letters.count <= bytes.count, Array(bytes[index..<index + letters.count]) == letters else {
            throw OAJSONParseError()
        }
        index += letters.count
    }

    private mutating func parseObject() throws -> OAJSON {
        index += 1
        var object = OAObject()
        skipSpace()
        if index < bytes.count, bytes[index] == UInt8(ascii: "}") { index += 1; return .object(object) }
        while true {
            skipSpace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw OAJSONParseError() }
            let key = try parseString()
            skipSpace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw OAJSONParseError() }
            index += 1
            object[key] = try parseValue()
            skipSpace()
            guard index < bytes.count else { throw OAJSONParseError() }
            if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
            if bytes[index] == UInt8(ascii: "}") { index += 1; return .object(object) }
            throw OAJSONParseError()
        }
    }

    private mutating func parseArray() throws -> OAJSON {
        index += 1
        var items: [OAJSON] = []
        skipSpace()
        if index < bytes.count, bytes[index] == UInt8(ascii: "]") { index += 1; return .array(items) }
        while true {
            items.append(try parseValue())
            skipSpace()
            guard index < bytes.count else { throw OAJSONParseError() }
            if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
            if bytes[index] == UInt8(ascii: "]") { index += 1; return .array(items) }
            throw OAJSONParseError()
        }
    }

    private mutating func parseNumber() throws -> OAJSON {
        let start = index
        var isFloat = false
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: ".") || byte == UInt8(ascii: "e") || byte == UInt8(ascii: "E") {
                isFloat = true
            } else if !(byte >= 0x30 && byte <= 0x39) && byte != UInt8(ascii: "-") && byte != UInt8(ascii: "+") {
                break
            }
            index += 1
        }
        let text = String(decoding: bytes[start..<index], as: UTF8.self)
        guard !text.isEmpty else { throw OAJSONParseError() }
        if !isFloat, let value = Int(text) { return .int(value) }
        guard let value = Double(text) else { throw OAJSONParseError() }
        return .double(value)
    }

    private mutating func parseString() throws -> String {
        index += 1
        var raw: [UInt8] = []
        var units: [UInt16] = []
        func flush() {
            if !raw.isEmpty { units.append(contentsOf: String(decoding: raw, as: UTF8.self).utf16); raw = [] }
        }
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == UInt8(ascii: "\"") {
                flush()
                return String(decoding: units, as: UTF16.self)
            }
            guard byte == UInt8(ascii: "\\") else { raw.append(byte); continue }
            guard index < bytes.count else { throw OAJSONParseError() }
            let escape = bytes[index]
            index += 1
            flush()
            switch escape {
            case UInt8(ascii: "n"): units.append(0x0A)
            case UInt8(ascii: "t"): units.append(0x09)
            case UInt8(ascii: "r"): units.append(0x0D)
            case UInt8(ascii: "b"): units.append(0x08)
            case UInt8(ascii: "f"): units.append(0x0C)
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): units.append(UInt16(escape))
            case UInt8(ascii: "u"):
                guard index + 4 <= bytes.count,
                      let unit = UInt16(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16) else {
                    throw OAJSONParseError()
                }
                index += 4
                units.append(unit)
            default: throw OAJSONParseError()
            }
        }
        throw OAJSONParseError()
    }
}
