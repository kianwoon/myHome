import Foundation
import TuyaCloud
import TuyaLocal

/// Conversions between what the Swift callers hold (`[String: Any]`, the shape
/// JSONSerialization produces for the Python bridge's replies) and the ordered
/// `TuyaJSON` the handlers work in. Requests enter and replies leave through a
/// JSONSerialization round trip, so a caller sees exactly the dynamic types it
/// saw from the Python bridge (NSNumber booleans and integers, NSNull).
enum BridgeJSON {
    /// The request as ordered JSON; nil when it is not JSON-representable.
    static func request(_ payload: [String: Any]) -> TuyaJSONObject? {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let parsed = try? TuyaJSON.parse(data) else { return nil }
        return parsed.objectValue
    }

    /// The reply as Foundation values, via JSON text (the wire form of the bridge).
    static func reply(_ object: TuyaJSONObject) -> [String: Any] {
        let text = TuyaJSON.object(object).compactString()
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            return [:]
        }
        return parsed
    }

    /// TuyaJSON to the local-wire value type (same shape, separate module).
    static func local(_ json: TuyaJSON) -> TuyaLocalValue? {
        try? TuyaLocalValue.parse(Array(json.compactString().utf8))
    }

    /// The local-wire value type back to TuyaJSON.
    static func json(_ value: TuyaLocalValue) -> TuyaJSON {
        (try? TuyaJSON.parse(value.compactString())) ?? .null
    }

    static func jsonObject(_ dps: [String: TuyaLocalValue]) -> TuyaJSONObject {
        // dp ids in numeric order, the order a device lists them in.
        let ordered = dps.keys.sorted { (Int($0) ?? Int.max, $0) < (Int($1) ?? Int.max, $1) }
        return TuyaJSONObject(ordered.map { ($0, json(dps[$0] ?? .null)) })
    }

    static func localDPS(_ object: TuyaJSONObject) -> [String: TuyaLocalValue]? {
        var result: [String: TuyaLocalValue] = [:]
        for member in object.members {
            guard let value = local(member.value) else { return nil }
            result[member.key] = value
        }
        return result
    }
}

// MARK: - Python-flavoured reads

extension TuyaJSON {
    /// Python `int(value)` for the JSON types a request can carry; nil where it raises.
    var pythonInt: Int? {
        switch self {
        case .int(let number): return number
        case .double(let number): return number.isFinite ? Int(number) : nil
        case .bool(let flag): return flag ? 1 : 0
        case .string(let text): return Int(text.trimmingCharacters(in: .whitespaces))
        case .null, .array, .object: return nil
        }
    }

    /// Python `float(value)`; nil where it raises.
    var pythonFloat: Double? {
        switch self {
        case .int(let number): return Double(number)
        case .double(let number): return number
        case .bool(let flag): return flag ? 1 : 0
        case .string(let text): return Double(text.trimmingCharacters(in: .whitespaces))
        case .null, .array, .object: return nil
        }
    }

    /// An integer-valued JSON number (not a bool): Python `isinstance(x, int)` minus bool.
    var isNumber: Bool {
        switch self {
        case .int, .double: return true
        default: return false
        }
    }

    /// Python `str(value)` for a scalar.
    var scalarText: String? {
        switch self {
        case .string(let text): return text
        case .int(let number): return String(number)
        case .double(let number): return String(number)
        case .bool(let flag): return flag ? "True" : "False"
        case .null, .array, .object: return nil
        }
    }
}

extension TuyaJSONObject {
    func string(_ key: String) -> String? { self[key]?.stringValue }
    func has(_ key: String) -> Bool { self[key] != nil }

    /// Sets a member and returns the object (builder style, keeps order).
    func setting(_ key: String, _ value: TuyaJSON) -> TuyaJSONObject {
        var copy = self
        copy[key] = value
        return copy
    }
}

extension TuyaJSON {
    /// An object from ordered pairs.
    static func pairs(_ list: [(String, TuyaJSON)]) -> TuyaJSON { .object(TuyaJSONObject(list)) }

    /// A string array.
    static func strings(_ list: [String]) -> TuyaJSON { .array(list.map { .string($0) }) }

    /// Optional text as a string or null.
    static func text(_ value: String?) -> TuyaJSON { value.map { .string($0) } ?? .null }
}
