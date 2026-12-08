import Foundation

/// A JSON value that keeps object key order, so a request body can be
/// serialised exactly like Python's json.dumps(separators=(",", ":")) and
/// server dict order (timer functions, schema entries) survives parsing.
public enum TuyaJSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([TuyaJSON])
    case object(TuyaJSONObject)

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

    public var arrayValue: [TuyaJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: TuyaJSONObject? {
        if case .object(let value) = self { return value }
        return nil
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// Python truthiness: None, False, 0, "", [] and {} are falsy.
    public var isTruthy: Bool {
        switch self {
        case .null: return false
        case .bool(let value): return value
        case .int(let value): return value != 0
        case .double(let value): return value != 0
        case .string(let value): return !value.isEmpty
        case .array(let value): return !value.isEmpty
        case .object(let value): return !value.isEmpty
        }
    }

    /// Python str() of a scalar; containers have no use as a query value.
    var pythonString: String? {
        switch self {
        case .string(let value): return value
        case .int(let value): return String(value)
        case .double(let value): return String(value)
        case .bool(let value): return value ? "True" : "False"
        case .null, .array, .object: return nil
        }
    }
}

/// Insertion-ordered string-keyed object. Equality ignores order, like a
/// Python dict comparison.
public struct TuyaJSONObject: Sendable, Equatable {
    public struct Member: Sendable {
        public let key: String
        public var value: TuyaJSON
    }

    public private(set) var members: [Member] = []

    public init() {}

    public init(_ pairs: [(String, TuyaJSON)]) {
        for (key, value) in pairs { self[key] = value }
    }

    public var isEmpty: Bool { members.isEmpty }
    public var count: Int { members.count }
    public var keys: [String] { members.map { $0.key } }

    /// Setting an existing key keeps its position (Python dict semantics).
    public subscript(key: String) -> TuyaJSON? {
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

    public static func == (lhs: TuyaJSONObject, rhs: TuyaJSONObject) -> Bool {
        guard lhs.members.count == rhs.members.count else { return false }
        for member in lhs.members where rhs[member.key] != member.value {
            return false
        }
        return true
    }
}

// MARK: - Literals

extension TuyaJSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByFloatLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(arrayLiteral elements: TuyaJSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, TuyaJSON)...) {
        self = .object(TuyaJSONObject(elements))
    }
}

extension TuyaJSONObject: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, TuyaJSON)...) {
        self.init(elements)
    }
}

// MARK: - Codable (object order is not preserved through Decoder)

extension TuyaJSON: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([TuyaJSON].self) {
            self = .array(value)
        } else {
            let value = try container.decode([String: TuyaJSON].self)
            self = .object(TuyaJSONObject(value.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value):
            var dictionary: [String: TuyaJSON] = [:]
            for member in value.members { dictionary[member.key] = member.value }
            try container.encode(dictionary)
        }
    }
}
