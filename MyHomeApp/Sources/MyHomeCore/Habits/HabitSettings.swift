// baseline-guard:allow new source file, no prior baseline
// Settings for habit learning: named defaults + UserDefaults override keys,
// clamped to a sane range (same pattern as ControlSettings / HousekeeperSettings).
// Everything learned stays on this Mac; nothing here is ever sent anywhere.
import Foundation

public extension AppSettings {
    /// Master switch: when off nothing is recorded and nothing is suggested.
    static let habitLearningEnabledKey = "habitLearningEnabled"
    static let defaultHabitLearningEnabled = true

    /// Commands closer together than this belong to one session ("one go").
    static let habitSessionGapKey = "habitSessionGapSeconds"
    static let defaultHabitSessionGap: TimeInterval = 300
    static let habitSessionGapRange: ClosedRange<TimeInterval> = 30...3600
    /// A session never spans longer than this, however steadily commands arrive.
    static let habitMaxSessionSpanKey = "habitMaxSessionSpanSeconds"
    static let defaultHabitMaxSessionSpan: TimeInterval = 900
    static let habitMaxSessionSpanRange: ClosedRange<TimeInterval> = 60...7200
    /// A set must recur on at least this many distinct days.
    static let habitMinDaysKey = "habitMinDays"
    static let defaultHabitMinDays = 3
    static let habitMinDaysRange = 2...30
    /// Sessions whose start times fall inside this window count as "the same time".
    static let habitTimeWindowKey = "habitTimeWindowMinutes"
    static let defaultHabitTimeWindow = 45
    static let habitTimeWindowRange = 5...720
    /// Longest set suggested as one routine.
    static let habitMaxActionsKey = "habitMaxActions"
    static let defaultHabitMaxActions = 8
    static let habitMaxActionsRange = 2...20
    /// Share of the days the set's devices were used at all that the whole set was done together.
    static let habitMinConfidenceKey = "habitMinConfidence"
    static let defaultHabitMinConfidence = 0.5
    static let habitMinConfidenceRange = 0.0...1.0
    /// A smaller set is dropped when a larger one containing it was seen on at least this share of its days.
    static let habitSupersetRatioKey = "habitSupersetRatio"
    static let defaultHabitSupersetRatio = 0.8
    static let habitSupersetRatioRange = 0.5...1.0
    /// Suggestions shown at once.
    static let habitMaxSuggestionsKey = "habitMaxSuggestions"
    static let defaultHabitMaxSuggestions = 5
    static let habitMaxSuggestionsRange = 1...20

    /// Local command log bounds.
    static let habitLogMaxEntriesKey = "habitLogMaxEntries"
    static let defaultHabitLogMaxEntries = 2000
    static let habitLogMaxEntriesRange = 100...20000
    static let habitLogMaxAgeDaysKey = "habitLogMaxAgeDays"
    static let defaultHabitLogMaxAgeDays = 60
    static let habitLogMaxAgeDaysRange = 7...365
    /// Wait after the last new log entry before mining again.
    static let habitDebounceKey = "habitDebounceSeconds"
    static let defaultHabitDebounce: TimeInterval = 5
    static let habitDebounceRange: ClosedRange<TimeInterval> = 0.1...120

    static let habitLogFileName = "habit-log.json"
    static let habitDismissedFileName = "habit-dismissed.json"

    static func habitLearningEnabled(from defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: habitLearningEnabledKey) as? Bool ?? defaultHabitLearningEnabled
    }

    static func habitSessionGap(from defaults: UserDefaults = .standard) -> TimeInterval {
        habitClamped(defaults.object(forKey: habitSessionGapKey) as? Double, defaultHabitSessionGap, habitSessionGapRange)
    }

    static func habitMaxSessionSpan(from defaults: UserDefaults = .standard) -> TimeInterval {
        habitClamped(defaults.object(forKey: habitMaxSessionSpanKey) as? Double, defaultHabitMaxSessionSpan, habitMaxSessionSpanRange)
    }

    static func habitMinDays(from defaults: UserDefaults = .standard) -> Int {
        habitClamped(defaults.object(forKey: habitMinDaysKey) as? Int, defaultHabitMinDays, habitMinDaysRange)
    }

    static func habitTimeWindow(from defaults: UserDefaults = .standard) -> Int {
        habitClamped(defaults.object(forKey: habitTimeWindowKey) as? Int, defaultHabitTimeWindow, habitTimeWindowRange)
    }

    static func habitMaxActions(from defaults: UserDefaults = .standard) -> Int {
        habitClamped(defaults.object(forKey: habitMaxActionsKey) as? Int, defaultHabitMaxActions, habitMaxActionsRange)
    }

    static func habitMinConfidence(from defaults: UserDefaults = .standard) -> Double {
        habitClamped(defaults.object(forKey: habitMinConfidenceKey) as? Double, defaultHabitMinConfidence, habitMinConfidenceRange)
    }

    static func habitSupersetRatio(from defaults: UserDefaults = .standard) -> Double {
        habitClamped(defaults.object(forKey: habitSupersetRatioKey) as? Double, defaultHabitSupersetRatio, habitSupersetRatioRange)
    }

    static func habitMaxSuggestions(from defaults: UserDefaults = .standard) -> Int {
        habitClamped(defaults.object(forKey: habitMaxSuggestionsKey) as? Int, defaultHabitMaxSuggestions, habitMaxSuggestionsRange)
    }

    static func habitLogMaxEntries(from defaults: UserDefaults = .standard) -> Int {
        habitClamped(defaults.object(forKey: habitLogMaxEntriesKey) as? Int, defaultHabitLogMaxEntries, habitLogMaxEntriesRange)
    }

    static func habitLogMaxAge(from defaults: UserDefaults = .standard) -> TimeInterval {
        let days = habitClamped(defaults.object(forKey: habitLogMaxAgeDaysKey) as? Int, defaultHabitLogMaxAgeDays, habitLogMaxAgeDaysRange)
        return TimeInterval(days) * habitSecondsPerDay
    }

    static func habitDebounce(from defaults: UserDefaults = .standard) -> TimeInterval {
        habitClamped(defaults.object(forKey: habitDebounceKey) as? Double, defaultHabitDebounce, habitDebounceRange)
    }

    // allow-hardcode: calendar constant.
    static let habitSecondsPerDay: TimeInterval = 86_400

    private static func habitClamped<T: Comparable>(_ stored: T?, _ fallback: T, _ range: ClosedRange<T>) -> T {
        min(max(stored ?? fallback, range.lowerBound), range.upperBound)
    }
}

/// What the miner needs, snapshotted from AppSettings (or built by a test).
public struct HabitConfig: Equatable, Sendable {
    /// A habit is a set of at least this many actions.
    // allow-hardcode: the feature definition (one action is not a routine).
    public static let minimumActions = 2

    public var sessionGap: TimeInterval
    public var maxSessionSpan: TimeInterval
    public var minDays: Int
    public var timeWindowMinutes: Int
    public var maxActions: Int
    public var minConfidence: Double
    public var supersetRatio: Double
    /// Decides which day a command belongs to and which days are weekend days.
    public var calendar: Calendar

    public init(sessionGap: TimeInterval = AppSettings.defaultHabitSessionGap,
                maxSessionSpan: TimeInterval = AppSettings.defaultHabitMaxSessionSpan,
                minDays: Int = AppSettings.defaultHabitMinDays,
                timeWindowMinutes: Int = AppSettings.defaultHabitTimeWindow,
                maxActions: Int = AppSettings.defaultHabitMaxActions,
                minConfidence: Double = AppSettings.defaultHabitMinConfidence,
                supersetRatio: Double = AppSettings.defaultHabitSupersetRatio,
                calendar: Calendar = .current) {
        self.sessionGap = sessionGap
        self.maxSessionSpan = maxSessionSpan
        self.minDays = minDays
        self.timeWindowMinutes = timeWindowMinutes
        self.maxActions = maxActions
        self.minConfidence = minConfidence
        self.supersetRatio = supersetRatio
        self.calendar = calendar
    }

    public static func fromDefaults(_ defaults: UserDefaults = .standard, calendar: Calendar = .current) -> HabitConfig {
        HabitConfig(sessionGap: AppSettings.habitSessionGap(from: defaults),
                    maxSessionSpan: AppSettings.habitMaxSessionSpan(from: defaults),
                    minDays: AppSettings.habitMinDays(from: defaults),
                    timeWindowMinutes: AppSettings.habitTimeWindow(from: defaults),
                    maxActions: AppSettings.habitMaxActions(from: defaults),
                    minConfidence: AppSettings.habitMinConfidence(from: defaults),
                    supersetRatio: AppSettings.habitSupersetRatio(from: defaults),
                    calendar: calendar)
    }
}
