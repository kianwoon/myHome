import Foundation

/// One dimmable light as the "Brightness" bar sees it, whichever vendor it comes from. Callers pass
/// only lights that can be dimmed and reached.
public struct LitLight: Equatable, Sendable {
    public let id: String
    /// The light's own switch (a fan's light, not the fan); nil while nothing current is known.
    public let isOn: Bool?
    /// Last reported brightness percent; nil when it has not reported one.
    public let percent: Int?
    /// `percent` is remembered from before: the light's newest report carried its power alone.
    public let percentIsOld: Bool

    public init(id: String, isOn: Bool?, percent: Int?, percentIsOld: Bool = false) {
        self.id = id
        self.isOn = isOn
        self.percent = percent
        self.percentIsOld = percentIsOld
    }

    /// The average level of the lights that are on; nil when none reports one. A remembered level
    /// counts only when no light has a current one: another app may have changed it since.
    public static func averageLevel(_ lights: [LitLight]) -> Double? {
        let known = lights.filter { $0.isOn == true && $0.percent != nil }
        let current = known.filter { !$0.percentIsOld }
        let levels = (current.isEmpty ? known : current).compactMap(\.percent)
        return levels.isEmpty ? nil : Double(levels.reduce(0, +)) / Double(levels.count)
    }
}

/// The one rule of the "Brightness" bar on every app: it touches the lights that are on, and no
/// others. An unknown light is not on.
public struct LitBrightness: Equatable, Sendable {
    /// The slider's range. Its floor is above 0, because brightness 0 can switch a light off.
    public static let range = 1...100
    /// The same range for every light's own brightness slider: a level never switches a light off.
    public static let sliderRange = Double(range.lowerBound)...Double(range.upperBound)

    /// The lights to set, in the caller's order; never empty.
    public let ids: [String]
    /// The rounded average of the levels they report; nil when none reports one.
    public let average: Int?

    /// Nil when no light is on: there is nothing to set and the bar is hidden.
    public init?(_ lights: [LitLight]) {
        let lit = lights.filter { $0.isOn == true }
        guard !lit.isEmpty else { return nil }
        ids = lit.map(\.id)
        average = LitLight.averageLevel(lit).map { Self.clamped(Int($0.rounded())) }
    }

    public static func clamped(_ percent: Int) -> Int {
        min(max(percent, range.lowerBound), range.upperBound)
    }

    /// The raw value of a brightness datapoint for `percent` of its maximum: a multiple of the
    /// declared step, kept inside the declared range, so the lowest level never becomes 0.
    public static func raw(percent: Int, in declared: ClosedRange<Double>, step: Double?) -> Double {
        let wanted = Double(clamped(percent)) / Double(range.upperBound) * declared.upperBound
        let unit = step.flatMap { $0 > 0 ? $0 : nil } ?? 1
        return min(max((wanted / unit).rounded() * unit, declared.lowerBound), declared.upperBound)
    }

    /// The percent a raw brightness value stands for.
    public static func percent(raw: Double, in declared: ClosedRange<Double>) -> Int? {
        guard declared.upperBound > 0, raw.isFinite else { return nil }
        let share = min(max(raw / declared.upperBound, 0), 1)
        return clamped(Int((share * Double(range.upperBound)).rounded()))
    }
}

/// How far one brightness send is: the lights that finished, counted as each is confirmed.
public struct LitProgress: Equatable, Sendable {
    public let total: Int
    /// Took the level, or was found off and left alone.
    public private(set) var responded = 0
    public private(set) var failed = 0

    public init(total: Int) { self.total = max(total, 0) }

    public var done: Int { responded + failed }

    /// One more light finished.
    public mutating func settle(responded ok: Bool) {
        guard done < total else { return }
        if ok { responded += 1 } else { failed += 1 }
    }

    /// The send is over: its own count of failures is final, and every other light is done.
    public mutating func finish(failed count: Int) {
        failed = min(max(count, 0), total)
        responded = total - failed
    }

    /// Whether `total` segments fit in `width`, each at least `minimum` wide; else one plain bar.
    public static func fitsSegments(_ total: Int, width: Double, spacing: Double, minimum: Double) -> Bool {
        guard total > 0 else { return false }
        return (width - spacing * Double(total - 1)) / Double(total) >= minimum
    }
}

/// Which datapoints make a Tuya device a dimmable light, by Tuya's standard instruction codes.
public enum LitTuyaCodes {
    /// A light's own switch, also on a device that is something else first (a fan with a light).
    public static let lightSwitch = ["switch_led", "light"]
    public static let brightnessPrefix = "bright_value"
    /// The motor's own switch on a fan light, whose first on/off datapoint is the light: this one is
    /// the device's power, wherever it has one.
    public static let fanPower = ["fan_switch"]
}
