// baseline-guard:allow new source file, no prior baseline
// Settings for scene time triggers: named defaults + UserDefaults override keys,
// clamped to a sane range (same pattern as HabitSettings / HousekeeperSettings).
import Foundation

public extension AppSettings {
    /// A trigger missed while the Mac slept or the app was closed still runs when
    /// the app notices within this long; later than that it is skipped.
    static let sceneTriggerGraceKey = "sceneTriggerGraceSeconds"
    static let defaultSceneTriggerGrace: TimeInterval = 600
    /// Kept under a day, so at most one occurrence of a trigger can ever be due.
    static let sceneTriggerGraceRange: ClosedRange<TimeInterval> = 30...21_600

    /// A scheduled run speaks its outcome only when this is on (default off: it may be 11:30 PM in a bedroom).
    static let sceneTriggerAnnounceKey = "sceneTriggerAnnounce"
    static let defaultSceneTriggerAnnounce = false

    /// The timer is set this long after the fire time (and may be late by as much), so it never wakes just before it.
    static let sceneTriggerTimerSlackKey = "sceneTriggerTimerSlackSeconds"
    static let defaultSceneTriggerTimerSlack: TimeInterval = 0.5
    static let sceneTriggerTimerSlackRange: ClosedRange<TimeInterval> = 0.05...30

    /// After wake or launch, wait this long before catching up a missed trigger, so
    /// Wi-Fi and the bridge are back first (a catch-up is marked fired and never retried).
    static let sceneTriggerWakeSettleKey = "sceneTriggerWakeSettleSeconds"
    static let defaultSceneTriggerWakeSettle: TimeInterval = 20
    static let sceneTriggerWakeSettleRange: ClosedRange<TimeInterval> = 0...120

    static func sceneTriggerWakeSettle(from defaults: UserDefaults = .standard) -> TimeInterval {
        min(max(defaults.object(forKey: sceneTriggerWakeSettleKey) as? Double ?? defaultSceneTriggerWakeSettle,
                sceneTriggerWakeSettleRange.lowerBound), sceneTriggerWakeSettleRange.upperBound)
    }

    /// Per trigger: the occurrence it last fired (or was skipped) for, so a relaunch never repeats one.
    static let sceneTriggerMarksKey = "sceneTriggerMarks"

    static func sceneTriggerGrace(from defaults: UserDefaults = .standard) -> TimeInterval {
        min(max(defaults.object(forKey: sceneTriggerGraceKey) as? Double ?? defaultSceneTriggerGrace,
                sceneTriggerGraceRange.lowerBound), sceneTriggerGraceRange.upperBound)
    }

    static func sceneTriggerAnnounce(from defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: sceneTriggerAnnounceKey) as? Bool ?? defaultSceneTriggerAnnounce
    }

    static func sceneTriggerTimerSlack(from defaults: UserDefaults = .standard) -> TimeInterval {
        min(max(defaults.object(forKey: sceneTriggerTimerSlackKey) as? Double ?? defaultSceneTriggerTimerSlack,
                sceneTriggerTimerSlackRange.lowerBound), sceneTriggerTimerSlackRange.upperBound)
    }
}

/// What the scheduler needs, snapshotted from AppSettings (or built by a test).
public struct SceneTriggerConfig: Equatable, Sendable {
    public var grace: TimeInterval
    public var announce: Bool
    public var timerSlack: TimeInterval

    public init(grace: TimeInterval = AppSettings.defaultSceneTriggerGrace,
                announce: Bool = AppSettings.defaultSceneTriggerAnnounce,
                timerSlack: TimeInterval = AppSettings.defaultSceneTriggerTimerSlack) {
        self.grace = grace
        self.announce = announce
        self.timerSlack = timerSlack
    }

    public static func fromDefaults(_ defaults: UserDefaults = .standard) -> SceneTriggerConfig {
        SceneTriggerConfig(grace: AppSettings.sceneTriggerGrace(from: defaults),
                           announce: AppSettings.sceneTriggerAnnounce(from: defaults),
                           timerSlack: AppSettings.sceneTriggerTimerSlack(from: defaults))
    }
}
