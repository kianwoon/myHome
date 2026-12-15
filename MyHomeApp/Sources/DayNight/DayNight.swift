import Foundation

/// Which look an app shows: the Day look or the Night look.
public enum DayPhase: Sendable, Equatable {
    case day
    case night
}

/// The local-time window in which the Day look is shown; every other time is Night.
/// Independent of the system light/dark setting. There are no default hours: they
/// come only from configuration (see `init?(dictionary:)`).
public struct DayHours: Sendable, Equatable {
    /// Config key holding the Day start, "HH:mm".
    public static let startKey = "dayStart"
    /// Config key holding the Day end, "HH:mm".
    public static let endKey = "dayEnd"

    public let startHour: Int
    public let startMinute: Int
    public let endHour: Int
    public let endMinute: Int

    /// From a config dictionary {"dayStart": "HH:mm", "dayEnd": "HH:mm"}; nil when a key is
    /// missing, malformed, out of range, or start is not before end.
    public init?(dictionary: [String: String]) {
        guard let startText = dictionary[Self.startKey],
              let endText = dictionary[Self.endKey],
              let start = Self.parse(startText),
              let end = Self.parse(endText),
              start.hour * 60 + start.minute < end.hour * 60 + end.minute else { return nil }
        startHour = start.hour
        startMinute = start.minute
        endHour = end.hour
        endMinute = end.minute
    }

    /// .day when start <= local time-of-day < end, else .night.
    public func phase(at date: Date, calendar: Calendar) -> DayPhase {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minuteOfDay = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let isDay = minuteOfDay >= startHour * 60 + startMinute && minuteOfDay < endHour * 60 + endMinute
        return isDay ? .day : .night
    }

    /// The next moment after `date` when the phase flips (today's or tomorrow's start/end),
    /// in `calendar`'s time zone.
    public func nextChange(after date: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: date)
        var best: Date?
        for dayOffset in 0...2 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: today) else { continue }
            for (hour, minute) in [(startHour, startMinute), (endHour, endMinute)] {
                guard let moment = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                      moment > date else { continue }
                if best == nil || moment < best! { best = moment }
            }
            if best != nil { break }
        }
        // Unreachable for a valid calendar; fall back to one day ahead rather than crash.
        return best ?? date.addingTimeInterval(24 * 60 * 60)
    }

    /// "H:mm" or "HH:mm" with digits only, hour 0...23, minute 0...59.
    private static func parse(_ text: String) -> (hour: Int, minute: Int)? {
        let pieces = text.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count == 2,
              (1...2).contains(pieces[0].count), pieces[1].count == 2,
              pieces.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let hour = Int(pieces[0]), let minute = Int(pieces[1]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }
}
