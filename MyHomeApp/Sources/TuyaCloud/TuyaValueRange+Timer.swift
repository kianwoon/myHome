import Foundation
import PlugTimer

/// A Value dp that is a countdown in seconds: the lengths it takes, and its value in words.
extension TuyaValueRange {
    /// The timer rule when the dp with this code is a countdown in seconds; nil for any other number.
    public func countdownRule(code: String) -> TimerRule? {
        Countdown.isSeconds(code: code, unit: unit) ? .countdown(maxSeconds: max) : nil
    }

    /// "25 min" (or `offText` at zero) for a countdown, else the scaled number with its unit.
    public func text(raw: Int, code: String, offText: String) -> String {
        guard countdownRule(code: code) != nil else { return formatted(raw: raw) }
        return raw == 0 ? offText : TimerDuration.text(raw)
    }
}
