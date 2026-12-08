import Foundation

/// A JSON value that keeps object key order and the int/float distinction, so a
/// request body serialises exactly like Python's `json.dumps` and a server reply
/// round-trips the way tinytuya's dicts do.
public enum OAJSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([OAJSON])
    case object(OAObject)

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

    public var arrayValue: [OAJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: OAObject? {
        if case .object(let value) = self { return value }
        return nil
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// Python truthiness: None, False, 0, 0.0, "", [] and {} are falsy.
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

    /// `body.get("success")` is truthy: the envelope every Tuya reply carries.
    public var isSuccess: Bool { objectValue?[TuyaOpenAPIKeys.success]?.isTruthy ?? false }

    /// `body["result"]` of a reply envelope.
    public var result: OAJSON? { objectValue?[TuyaOpenAPIKeys.result] }

    public subscript(key: String) -> OAJSON? { objectValue?[key] }
}

/// An insertion-ordered JSON object.
public struct OAObject: Sendable, Equatable {
    public struct Pair: Sendable, Equatable {
        public var key: String
        public var value: OAJSON
    }

    public private(set) var pairs: [Pair] = []

    public init() {}

    public init(_ pairs: [(String, OAJSON)]) {
        for (key, value) in pairs { self[key] = value }
    }

    public var keys: [String] { pairs.map(\.key) }
    public var isEmpty: Bool { pairs.isEmpty }
    public var count: Int { pairs.count }

    /// Reads a key, or sets it in place (a new key is appended; nil removes).
    public subscript(key: String) -> OAJSON? {
        get { pairs.first { $0.key == key }?.value }
        set {
            if let index = pairs.firstIndex(where: { $0.key == key }) {
                if let newValue = newValue {
                    pairs[index].value = newValue
                } else {
                    pairs.remove(at: index)
                }
            } else if let newValue = newValue {
                pairs.append(Pair(key: key, value: newValue))
            }
        }
    }

    public func contains(_ key: String) -> Bool { pairs.contains { $0.key == key } }
}

extension OAJSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByFloatLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(arrayLiteral elements: OAJSON...) { self = .array(elements) }
    public init(nilLiteral: ()) { self = .null }
    public init(dictionaryLiteral elements: (String, OAJSON)...) { self = .object(OAObject(elements)) }
}
