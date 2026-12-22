import Foundation

/// Any JSON value. Lets an app carry the parts of a shared scene it does not understand and write
/// them back unchanged, instead of losing them the next time it saves.
public enum SyncJSON: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([SyncJSON])
    case object([String: SyncJSON])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null; return }
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Int.self) { self = .int(value); return }
        if let value = try? container.decode(Double.self) { self = .double(value); return }
        if let value = try? container.decode(String.self) { self = .string(value); return }
        if let value = try? container.decode([SyncJSON].self) { self = .array(value); return }
        self = .object(try container.decode([String: SyncJSON].self))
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
        case .object(let value): try container.encode(value)
        }
    }

    public subscript(key: String) -> SyncJSON? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }

    public var stringValue: String? { if case .string(let value) = self { return value }; return nil }
    public var boolValue: Bool? { if case .bool(let value) = self { return value }; return nil }
    public var intValue: Int? { if case .int(let value) = self { return value }; return nil }
    public var arrayValue: [SyncJSON]? { if case .array(let value) = self { return value }; return nil }
    public var objectValue: [String: SyncJSON]? { if case .object(let value) = self { return value }; return nil }

    /// The JSON of any encodable value; nil when it cannot be encoded.
    public init?<Value: Encodable>(encoding value: Value) {
        guard let data = try? JSONEncoder().encode(value),
              let json = try? JSONDecoder().decode(SyncJSON.self, from: data) else { return nil }
        self = json
    }

    /// This JSON read as `type`; nil when it does not fit.
    public func decoded<Value: Decodable>(as type: Value.Type) -> Value? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Stable bytes: sorted keys, so an unchanged value always encodes the same.
    public var stableData: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }
}

/// The keys of an object its reader does not know, kept so writing the object back loses nothing.
public struct SyncExtras: Hashable, Sendable {
    public private(set) var fields: [String: SyncJSON]

    public init(_ fields: [String: SyncJSON] = [:]) { self.fields = fields }

    /// Everything in the object being decoded except `known`; none when it is not an object.
    public init(from decoder: Decoder, excluding known: Set<String>) {
        let all = (try? [String: SyncJSON](from: decoder)) ?? [:]
        fields = all.filter { !known.contains($0.key) }
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// Adds the kept keys to the object being encoded.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AnyKey.self)
        for (key, value) in fields { try container.encode(value, forKey: AnyKey(stringValue: key)) }
    }
}
