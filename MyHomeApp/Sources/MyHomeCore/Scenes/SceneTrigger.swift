// baseline-guard:allow new source file, no prior baseline
// A time trigger on a scene: "run Good night at 11:30 PM every day". Pure value
// type: when it next fires is computed from a calendar passed in (local time,
// DST-safe), so the scheduler and the tests drive it with any clock.
//
// Weekdays use Calendar's numbering (1 = Sunday ... 7 = Saturday); all seven
// means daily. One occurrence per local day, so the repeated hour of a
// fall-back day can never fire twice, and a time that does not exist on a
// spring-forward day fires at the next valid time.
import Foundation

public struct SceneTrigger: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: UUID
    public var hour: Int
    public var minute: Int
    /// Calendar weekday numbers, 1...7.
    public var weekdays: Set<Int>
    public var enabled: Bool

    // allow-hardcode: Gregorian weekday numbering and clock arithmetic.
    public static let allDays: Set<Int> = Set(1...7)
    public static let weekdayDays: Set<Int> = [2, 3, 4, 5, 6]
    public static let weekendDays: Set<Int> = HabitMinerConstants.weekendWeekdays
    public static let hoursPerDay = 24
    public static let minutesPerHour = 60
    static let halfDayHours = 12
    /// How far ahead the next occurrence is searched (a week plus slack for DST).
    static let searchDays = 8

    public init(id: UUID = UUID(), hour: Int, minute: Int, weekdays: Set<Int> = SceneTrigger.allDays, enabled: Bool = true) {
        self.id = id
        self.hour = min(max(hour, 0), Self.hoursPerDay - 1)
        self.minute = min(max(minute, 0), Self.minutesPerHour - 1)
        self.weekdays = weekdays.intersection(Self.allDays)
        self.enabled = enabled
    }

    /// Identity of WHEN it fires: a change to it restarts the trigger's fire history.
    var signature: String {
        "\(hour):\(minute):\(weekdays.sorted().map(String.init).joined(separator: ","))"
    }

    // MARK: Next occurrence

    /// The first occurrence strictly after `date`, nil when disabled or no day is chosen.
    public func nextOccurrence(after date: Date, calendar: Calendar) -> Date? {
        guard enabled, !weekdays.isEmpty else { return nil }
        let firstDay = calendar.startOfDay(for: date)
        for offset in 0..<Self.searchDays {
            guard let day = calendar.date(byAdding: .day, value: offset, to: firstDay),
                  weekdays.contains(calendar.component(.weekday, from: day)),
                  let moment = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                                             matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward),
                  moment > date else { continue }
            return moment
        }
        return nil
    }

    // MARK: Wording

    /// "11:30 PM daily", "9:10 AM weekdays", "8:00 AM weekends", "Mon, Wed, Fri 7:00 AM".
    public var summary: String {
        let time = timeText
        // allow-hardcode: UI copy.
        if weekdays.isEmpty { return "\(time) never" }
        if weekdays == Self.allDays { return "\(time) daily" }
        if weekdays == Self.weekdayDays { return "\(time) weekdays" }
        if weekdays == Self.weekendDays { return "\(time) weekends" }
        return "\(Self.dayNames(weekdays)) \(time)"
    }

    /// "11:30 PM".
    public var timeText: String {
        let twelve = hour % Self.halfDayHours == 0 ? Self.halfDayHours : hour % Self.halfDayHours
        // allow-hardcode: UI copy.
        return String(format: "%d:%02d %@", twelve, minute, hour < Self.halfDayHours ? "AM" : "PM")
    }

    // allow-hardcode: UI copy; Monday first.
    private static let shortNames: [(day: Int, name: String)] = [(2, "Mon"), (3, "Tue"), (4, "Wed"), (5, "Thu"), (6, "Fri"), (7, "Sat"), (1, "Sun")]

    public static func dayNames(_ days: Set<Int>) -> String {
        shortNames.filter { days.contains($0.day) }.map(\.name).joined(separator: ", ")
    }

    /// "runs 11:30 PM daily, 9:10 AM weekdays" for a confirmation question; empty when there are none.
    public static func runsText(_ triggers: [SceneTrigger]) -> String {
        guard !triggers.isEmpty else { return "" }
        // allow-hardcode: spoken UI copy.
        return "runs " + triggers.map { $0.enabled ? $0.summary : "\($0.summary) (paused)" }.joined(separator: ", ")
    }

    // MARK: Parsing (voice)

    /// "23:30" or "9:05" (24-hour) as hour and minute; nil when it is not a time of day.
    public static func parseTime(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0..<hoursPerDay).contains(hour), (0..<minutesPerHour).contains(minute) else { return nil }
        return (hour, minute)
    }

    /// "daily" | "weekdays" | "weekends" | day names ("mon", "Saturday") as a weekday set; nil when unreadable.
    public static func parseDays(_ words: [String]) -> Set<Int>? {
        var days = Set<Int>()
        for raw in words {
            let word = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch word {
            case "daily", "every day", "everyday", "each day": days.formUnion(allDays)
            case "weekdays", "weekday": days.formUnion(weekdayDays)
            case "weekends", "weekend": days.formUnion(weekendDays)
            default:
                guard word.count >= 3, let match = shortNames.first(where: { word.hasPrefix($0.name.lowercased()) }) else { return nil }
                days.insert(match.day)
            }
        }
        return days.isEmpty ? nil : days
    }
}

public extension HomeScene {
    /// When it next runs by itself: "11:30 PM" today, "Tue 11:30 PM" later; nil with no enabled trigger.
    func nextRunText(after now: Date, calendar: Calendar) -> String? {
        guard let next = nextRun(after: now, calendar: calendar) else { return nil }
        let parts = calendar.dateComponents([.hour, .minute, .weekday], from: next)
        let time = SceneTrigger(hour: parts.hour ?? 0, minute: parts.minute ?? 0).timeText
        if calendar.isDate(next, inSameDayAs: now) { return time }
        return "\(SceneTrigger.dayNames([parts.weekday ?? 1])) \(time)"
    }
}

/// A trigger as the model names it: a time and optionally days (nil: any, when removing; daily, when adding).
public struct TriggerSpec: Equatable, Sendable {
    public var hour: Int
    public var minute: Int
    public var days: Set<Int>?

    public init(hour: Int, minute: Int, days: Set<Int>? = nil) {
        self.hour = hour
        self.minute = minute
        self.days = days
    }

    public var trigger: SceneTrigger { SceneTrigger(hour: hour, minute: minute, weekdays: days ?? SceneTrigger.allDays) }

    /// Whether this names `trigger`: same time, and the same days when it says which.
    public func matches(_ trigger: SceneTrigger) -> Bool {
        trigger.hour == hour && trigger.minute == minute && (days == nil || days == trigger.weekdays)
    }
}
