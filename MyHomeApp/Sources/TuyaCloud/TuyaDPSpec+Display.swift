import Foundation

/// Presentation helpers derived only from a dp's schema entry: a readable
/// label, enum options and a numeric range. Nothing here names a device,
/// product or dp code.
extension TuyaDPSpec {
    /// Schema name trimmed; nil when absent or blank.
    static func cleanName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// A code or enum string made readable: underscores to spaces, first
    /// letter capitalised ("fan_speed" -> "Fan speed").
    public static func readable(_ raw: String) -> String {
        let spaced = raw.replacingOccurrences(of: "_", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard let first = spaced.first else { return raw }
        return first.uppercased() + spaced.dropFirst()
    }

    /// The schema's name when it has one, else the code made readable.
    public var label: String { Self.cleanName(name) ?? Self.readable(code) }

    /// Enum range as the raw strings the cloud accepts; empty for other types.
    public var enumOptions: [String] {
        (values.objectValue?["range"]?.arrayValue ?? []).compactMap(\.stringValue)
    }

    /// Numeric range of a Value dp; nil when min/max are missing or inverted.
    public var valueRange: TuyaValueRange? { TuyaValueRange(values: values) }
}

/// A Value dp's min/max/step/scale/unit. Raw values are integers; the shown
/// value is raw / 10^scale.
public struct TuyaValueRange: Sendable, Equatable {
    public let min: Int
    public let max: Int
    public let scale: Int
    /// Raw-unit increment between allowed values (>= 1).
    public let step: Int
    public let unit: String?

    /// Tuya's protocol defaults for a Value dp that omits them.
    static let defaultScale = 0
    static let defaultStep = 1

    public init(min: Int, max: Int, scale: Int, step: Int, unit: String?) {
        self.min = min
        self.max = max
        self.scale = Swift.max(scale, 0)
        self.step = Swift.max(step, 1)
        self.unit = unit.flatMap { $0.isEmpty ? nil : $0 }
    }

    public init?(values: TuyaJSON) {
        guard let object = values.objectValue,
              let low = object["min"]?.numberValue, let high = object["max"]?.numberValue,
              high > low else { return nil }
        self.init(min: Int(low.rounded()), max: Int(high.rounded()),
                  scale: Int(object["scale"]?.numberValue ?? Double(Self.defaultScale)),
                  step: Int(object["step"]?.numberValue ?? Double(Self.defaultStep)),
                  unit: object["unit"]?.stringValue)
    }

    private var factor: Double { pow(10, Double(scale)) }

    public var displayMin: Double { Double(min) / factor }
    public var displayMax: Double { Double(max) / factor }
    public var displayStep: Double { Double(step) / factor }

    public func display(_ raw: Int) -> Double { Double(raw) / factor }

    /// The nearest allowed raw value (min + n * step, within min...max) for a
    /// value on the displayed scale.
    public func snappedRaw(fromDisplay value: Double) -> Int {
        let raw = (value * factor).rounded()
        let clamped = Swift.min(Swift.max(raw, Double(min)), Double(max))
        var steps = ((clamped - Double(min)) / Double(step)).rounded()
        if Double(min) + steps * Double(step) > Double(max) { steps -= 1 }
        return min + Int(steps) * step
    }

    /// "21.5 unit": `scale` decimals, then the unit when there is one.
    public func formatted(raw: Int) -> String {
        let text = String(format: "%.\(scale)f", display(raw))
        guard let unit = unit else { return text }
        return text + " " + unit
    }
}

extension TuyaJSON {
    /// Numeric value of an int or double; nil for other cases.
    public var numberValue: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }

    /// Equality that treats 5 and 5.0 as the same, for confirming a publish.
    public func sameValue(as other: TuyaJSON) -> Bool {
        if let lhs = numberValue, let rhs = other.numberValue { return lhs == rhs }
        return self == other
    }
}
