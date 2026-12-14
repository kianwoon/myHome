// baseline-guard:allow new capability layer source, no prior baseline
import Foundation

/// General rule: CONTROLS ARE DERIVED FROM UPSTREAM CAPABILITY METADATA (the
/// Tuya cloud specification). Each declared Boolean dp renders a toggle, each
/// Enum dp renders a picker over its declared range, and each Integer dp with
/// a declared range renders a slider using those bounds. Inferred dps shapes
/// are a FALLBACK only for dps the spec does not declare (e.g. the Study
/// Fan's gear dp 3).
public struct DPDeclaration: Decodable, Hashable {
    public let code: String
    public let type: String
    public let values: [String: DPSValue]
    /// The schema's access mode as the roster stores it from the cloud spec
    /// (TuyaDPSpec.access: "rw", "ro", "wr"); nil when the source did not say.
    public let access: String?

    private enum CodingKeys: String, CodingKey {
        case code, type, values, access
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = (try? container.decode(String.self, forKey: .code)) ?? ""
        type = (try? container.decode(String.self, forKey: .type)) ?? ""
        if let decoded = try? container.decode([String: DPSValue].self, forKey: .values) {
            values = decoded
        } else {
            values = [:]
        }
        access = try? container.decodeIfPresent(String.self, forKey: .access)
    }
}

public enum CapabilityKind {
    case boolean
    case enumeration
    case integer
    case other
}

public struct Capability: Identifiable, Hashable {
    public let dpId: String
    public let code: String
    public let type: String
    public let range: [String]
    public let minValue: Double?
    public let maxValue: Double?
    public let step: Double?
    public let unit: String?
    /// Decimal places the raw integer carries (Tuya "scale"): shown value = raw / 10^scale.
    public let scale: Int
    public let access: String?

    public var id: String { dpId }

    public init(dpId: String, declaration: DPDeclaration) {
        self.dpId = dpId
        code = declaration.code
        type = declaration.type
        access = declaration.access

        let values = declaration.values
        range = (values["range"]?.arrayValue ?? []).compactMap { value in
            value.stringValue ?? value.description
        }
        minValue = values["min"]?.doubleValue
        maxValue = values["max"]?.doubleValue
        step = values["step"]?.doubleValue
        unit = values["unit"]?.stringValue
        scale = max(Int((values["scale"]?.doubleValue ?? 0).rounded()), 0)
    }

    /// Writable unless the schema's stated mode has no "w" — the same rule as
    /// TuyaDPSpec.isWritable, which the iPhone/iPad pages already gate on.
    /// Read-only dps (measurements, calibration, internal fields) are never controls.
    public var isWritable: Bool { access.map { $0.lowercased().contains("w") } ?? true }

    /// A raw reported integer in display units (applies the declared scale).
    public func scaled(_ raw: Double) -> Double {
        scale == 0 ? raw : raw / pow(10, Double(scale))
    }

    /// A raw reported integer as display text, with as many decimals as the scale declares.
    public func displayNumber(_ raw: Double) -> String {
        guard scale > 0 else { return DPSValue.format(raw) }
        return String(format: "%.\(scale)f", scaled(raw))
    }

    public var kind: CapabilityKind {
        switch type.lowercased() {
        case "boolean": return .boolean
        case "enum": return .enumeration
        case "integer", "value": return .integer
        default: return .other
        }
    }

    public var isInteractive: Bool {
        guard isWritable else { return false }
        switch kind {
        case .boolean:
            return true
        case .enumeration:
            return !range.isEmpty
        case .integer:
            return minValue != nil && maxValue != nil
        case .other:
            return isInching
        }
    }

    /// A real measurement: the dp declares a unit and is either read-only or a
    /// number (a writable number with a unit, e.g. accumulated kWh, is a value to
    /// read, not a slider). Read-only dps with no unit (calibration, test bits,
    /// faults) are not measurements.
    public var isMeasurement: Bool {
        guard let unit, !unit.isEmpty else { return false }
        return !isWritable || kind == .integer
    }

    public var displayName: String {
        guard !code.isEmpty else { return "DP \(dpId)" }
        let spaced = code.replacingOccurrences(of: "_", with: " ")
        guard let first = spaced.first else { return spaced }
        return String(first).uppercased() + spaced.dropFirst()
    }
}

public extension Device {
    var capabilities: [Capability] {
        (spec ?? [:]).map { Capability(dpId: $0.key, declaration: $0.value) }
            .sorted { left, right in
                if let l = Int(left.dpId), let r = Int(right.dpId) { return l < r }
                return left.dpId < right.dpId
            }
    }
}

public extension Capability {
    /// Human-readable reading of a reported value, driven by this dp's own
    /// declaration (type + unit) rather than a per-index guess.
    func formatted(_ value: DPSValue) -> String {
        switch kind {
        case .boolean:
            if let flag = value.boolValue { return flag ? "On" : "Off" }
        case .integer:
            if let number = value.doubleValue {
                let text = displayNumber(number)
                guard let unit, !unit.isEmpty else { return text }
                return "\(text) \(unit)"
            }
        case .enumeration, .other:
            break
        }
        return value.stringValue ?? value.description
    }
}
