import Foundation

/// A JSON value that keeps object key order, so a command payload can be
/// serialised like Python's json.dumps and the device sees tinytuya's bytes.
/// Same shape as TuyaCloud's TuyaJSON; this module has no dependency on it.
public enum TuyaLocalValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([TuyaLocalValue])
    case object(TuyaLocalObject)

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        if case .int(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var objectValue: TuyaLocalObject? {
        if case .object(let value) = self { return value }
        return nil
    }
}

/// Insertion-ordered string-keyed object. Equality ignores order, like a
/// Python dict comparison.
public struct TuyaLocalObject: Sendable, Equatable {
    public struct Member: Sendable {
        public let key: String
        public var value: TuyaLocalValue
    }

    public private(set) var members: [Member] = []

    public init() {}

    public init(_ pairs: [(String, TuyaLocalValue)]) {
        for (key, value) in pairs { self[key] = value }
    }

    public var isEmpty: Bool { members.isEmpty }
    public var keys: [String] { members.map { $0.key } }

    /// Setting an existing key keeps its position (Python dict semantics).
    public subscript(key: String) -> TuyaLocalValue? {
        get { members.first { $0.key == key }?.value }
        set {
            if let index = members.firstIndex(where: { $0.key == key }) {
                if let newValue = newValue {
                    members[index].value = newValue
                } else {
                    members.remove(at: index)
                }
            } else if let newValue = newValue {
                members.append(Member(key: key, value: newValue))
            }
        }
    }

    /// The members as a plain dictionary (order dropped).
    public var dictionary: [String: TuyaLocalValue] {
        var result: [String: TuyaLocalValue] = [:]
        for member in members { result[member.key] = member.value }
        return result
    }

    public static func == (lhs: TuyaLocalObject, rhs: TuyaLocalObject) -> Bool {
        guard lhs.members.count == rhs.members.count else { return false }
        for member in lhs.members where rhs[member.key] != member.value {
            return false
        }
        return true
    }
}

extension TuyaLocalValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByFloatLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
}

// MARK: - Serialiser

extension TuyaLocalValue {
    /// Compact, ASCII-only serialisation matching Python json.dumps with
    /// separators=(",", ":") and ensure_ascii=True. Non-finite doubles become null.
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
