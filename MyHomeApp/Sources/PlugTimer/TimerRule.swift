import Foundation

/// What a plug timer accepts and which lengths are offered as quick choices, the same on Mac, iPhone
/// and iPad.
public struct TimerRule: Equatable, Sendable {
    /// Quick choices in seconds, none above the maximum. Zero is "Off".
    public let presets: [Int]
    public let maxSeconds: Int
    /// Whether zero is a choice: it switches a countdown off, but auto-off has its own switch.
    public let allowsOff: Bool

    private init(presets: [Int], maxSeconds: Int, allowsOff: Bool) {
        self.presets = presets.filter { $0 <= maxSeconds }
        self.maxSeconds = maxSeconds
        self.allowsOff = allowsOff
    }

    /// A one-time countdown, up to the maximum the device declares.
    public static func countdown(maxSeconds: Int) -> TimerRule {
        TimerRule(presets: [0, 900, 1800, 3600, 7200, 14400, 28800], maxSeconds: maxSeconds, allowsOff: true)
    }

    /// Auto-off after every turn-on. The device declares no maximum, so it is what the format can hold.
    public static let autoOff = TimerRule(presets: [60, 300, 600, 900, 1800, 3600],
                                          maxSeconds: InchingSetting.maxSeconds, allowsOff: false)

    /// The length to send for an entry; nil when it may not be set.
    public func accepted(_ duration: TimerDuration) -> Int? {
        guard let total = duration.total, total > 0 || allowsOff else { return nil }
        return total
    }

    /// The quick choices plus the current length when it is not one of them.
    public func choices(including current: Int) -> [Int] {
        presets.contains(current) ? presets : presets + [current]
    }
}
