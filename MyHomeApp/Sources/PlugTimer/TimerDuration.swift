import Foundation

/// A timer length as hours, minutes and seconds, for an entry control: what may be picked under the
/// device's own maximum, and the seconds that go out.
public struct TimerDuration: Equatable, Sendable {
    private static let sixty = 60
    private static let secondsPerHour = sixty * sixty

    public let maxSeconds: Int
    public var hours: Int
    public var minutes: Int
    public var secondsPart: Int

    /// Starts at `seconds`, never above the maximum.
    public init(seconds: Int, maxSeconds: Int) {
        self.maxSeconds = maxSeconds
        let total = min(max(seconds, 0), maxSeconds)
        hours = total / Self.secondsPerHour
        minutes = total % Self.secondsPerHour / Self.sixty
        secondsPart = total % Self.sixty
    }

    /// The length in seconds; nil when it is negative or above the maximum. Each part is checked before
    /// it is multiplied, so no typed number can overflow.
    public var total: Int? {
        guard (0...maxSeconds / Self.secondsPerHour).contains(hours),
              (0...maxSeconds / Self.sixty).contains(minutes),
              (0...maxSeconds).contains(secondsPart) else { return nil }
        let sum = hours * Self.secondsPerHour + minutes * Self.sixty + secondsPart
        return sum <= maxSeconds ? sum : nil
    }

    /// The same length, or the maximum when it is above that.
    public var limited: TimerDuration { TimerDuration(seconds: total ?? maxSeconds, maxSeconds: maxSeconds) }

    // What a wheel offers: at the top hour (and minute) only what still fits under the maximum.
    public var hourChoices: ClosedRange<Int> { 0...top.hours }
    public var minuteChoices: ClosedRange<Int> { 0...(hours < top.hours ? Self.sixty - 1 : top.minutes) }
    public var secondChoices: ClosedRange<Int> {
        let atTop = hours >= top.hours && minutes >= top.minutes
        return 0...(atTop ? top.secondsPart : Self.sixty - 1)
    }

    private var top: TimerDuration { TimerDuration(seconds: maxSeconds, maxSeconds: maxSeconds) }

    /// The exact length in words: "25 min", "1h 5m", "24 min 37 s". Seconds are kept, so a length the
    /// plug holds is never shown as a different one.
    public static func text(_ seconds: Int) -> String {
        let hours = seconds / secondsPerHour
        let minutes = seconds % secondsPerHour / sixty
        let rest = seconds % sixty
        let parts = hours > 0
            ? ["\(hours)h", minutes > 0 ? "\(minutes)m" : nil, rest > 0 ? "\(rest)s" : nil]
            : [minutes > 0 ? "\(minutes) min" : nil, rest > 0 || minutes == 0 ? "\(rest) s" : nil]
        return parts.compactMap { $0 }.joined(separator: " ")
    }
}
