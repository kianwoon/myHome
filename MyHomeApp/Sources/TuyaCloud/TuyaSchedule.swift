import Foundation
import PlugTimer

/// Pure helpers behind the device schedules screen: the weekday mask, the
/// clock text, the timer body and the readable action. Nothing here names a
/// device, product or dp code; localised words are passed in by the caller.

/// The seven-character weekday mask a timer carries, Monday first
/// ("1010000" = Monday and Wednesday; all zeros = once).
public enum TuyaRepeatDays {
    public static let count = 7

    /// Days are Monday-first indexes 0...6; anything else is ignored.
    public static func encode(_ days: Set<Int>) -> String {
        String((0..<count).map { days.contains($0) ? "1" : "0" })
    }

    public static func decode(_ loops: String) -> Set<Int> {
        Set(loops.prefix(count).enumerated().compactMap { $0.element == "1" ? $0.offset : nil })
    }

    /// Monday-first index of a Calendar weekday (1 = Sunday ... 7 = Saturday).
    public static func index(forCalendarWeekday weekday: Int) -> Int {
        ((weekday - 1) + 6) % count
    }

    /// The seven indexes starting at the calendar's first weekday.
    public static func orderedIndexes(firstWeekday: Int) -> [Int] {
        let start = index(forCalendarWeekday: firstWeekday)
        return (0..<count).map { (start + $0) % count }
    }

    /// Short weekday names for Monday-first indexes, in the calendar's locale.
    public static func shortNames(calendar: Calendar) -> [String] {
        let symbols = calendar.shortWeekdaySymbols
        guard symbols.count == count else { return [] }
        return (0..<count).map { symbols[($0 + 1) % count] }
    }

    /// "Once", "Every day", or the day names in `order` joined by `separator`.
    public static func summary(_ days: Set<Int>, names: [String], order: [Int],
                               everyDay: String, once: String, separator: String) -> String {
        let valid = days.filter { (0..<count).contains($0) }
        if valid.isEmpty { return once }
        if valid.count == count { return everyDay }
        return order.filter { valid.contains($0) && $0 < names.count }
            .map { names[$0] }.joined(separator: separator)
    }
}

/// The "HH:mm" clock text and "+HH:MM" zone offset the timer calls carry.
public enum TuyaScheduleClock {
    public static func format(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }

    public static func parse(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return (hour, minute)
    }

    /// "+08:00" / "-05:30" for an offset from UTC in seconds.
    public static func offset(seconds: Int) -> String {
        let minutes = abs(seconds) / 60
        return String(format: "%@%02d:%02d", seconds < 0 ? "-" : "+", minutes / 60, minutes % 60)
    }
}

/// One cloud timer group as the screen lists it (its first timer).
public struct TuyaScheduleItem: Identifiable, Equatable, Sendable {
    public let category: String
    public let groupId: String
    public let aliasName: String
    public let time: String
    public let loops: String
    public let enabled: Bool
    public let functions: [TuyaTimerFunction]
    /// The group's further timer points (normally none), kept so an edit
    /// does not drop them.
    public let otherPoints: [TuyaTimerInstruct]

    public var id: String { category + "/" + groupId }
    public var days: Set<Int> { TuyaRepeatDays.decode(loops) }

    /// A status of 0 / false / "0" is off; anything else is on.
    public static func isEnabled(_ status: TuyaJSON) -> Bool {
        if let flag = status.boolValue { return flag }
        if let number = status.numberValue { return number != 0 }
        if let text = status.stringValue { return text != "0" && text.lowercased() != "false" }
        return true
    }

    /// One item per group that has a timer, earliest clock time first.
    public static func items(from entries: [TuyaTimerEntry]) -> [TuyaScheduleItem] {
        var items: [TuyaScheduleItem] = []
        for entry in entries {
            for group in entry.groups where !group.id.isEmpty {
                guard let timer = group.timers.first else { continue }
                items.append(TuyaScheduleItem(
                    category: entry.categoryName, groupId: group.id, aliasName: timer.aliasName,
                    time: timer.time, loops: timer.loops, enabled: isEnabled(timer.status),
                    functions: timer.functions,
                    otherPoints: group.timers.dropFirst().map {
                        TuyaTimerInstruct(time: $0.time, functions: $0.functions)
                    }))
            }
        }
        func minutes(_ item: TuyaScheduleItem) -> Int {
            TuyaScheduleClock.parse(item.time).map { $0.hour * 60 + $0.minute } ?? Int.max
        }
        return items.sorted { (minutes($0), $0.id) < (minutes($1), $1.id) }
    }
}

/// The action of a schedule as words: the dp's label and its value's label.
public struct TuyaScheduleActionText: Equatable, Sendable {
    public let label: String
    public let value: String
}

public enum TuyaScheduleAction {
    /// The dp a timer function addresses: the app API keys functions by dp
    /// id, so match the id first and fall back to the code.
    public static func dpSpec(for key: String, in spec: TuyaProductSpec?) -> TuyaDPSpec? {
        guard let spec = spec else { return nil }
        if let byId = spec.spec[key] { return byId }
        return spec.spec.values.first { $0.code == key }
    }

    /// The value in words: on/off for booleans, the readable option for an
    /// enum, the scaled number with its unit for a value dp.
    public static func valueText(_ value: TuyaJSON, dp: TuyaDPSpec?, onText: String, offText: String) -> String {
        if let flag = value.boolValue, !isNumeric(value) { return flag ? onText : offText }
        if let dp, let range = dp.valueRange, let number = value.numberValue {
            return range.text(raw: Int(number.rounded()), code: dp.code, offText: offText)
        }
        if let text = value.stringValue { return TuyaDPSpec.readable(text) }
        switch value {
        case .int(let number): return String(number)
        case .double(let number): return String(number)
        default: return ""
        }
    }

    private static func isNumeric(_ value: TuyaJSON) -> Bool { value.numberValue != nil }

    public static func describe(_ function: TuyaTimerFunction, spec: TuyaProductSpec?, onText: String,
                                offText: String, readerLanguage: Locale.Language = .reader) -> TuyaScheduleActionText {
        let dp = dpSpec(for: function.code, in: spec)
        let timer = dp.flatMap { dp in dp.valueRange?.countdownRule(code: dp.code).map { _ in Countdown.title(code: dp.code) } }
        return TuyaScheduleActionText(
            label: timer ?? dp?.label(readerLanguage: readerLanguage) ?? TuyaDPSpec.readable(function.code),
            value: valueText(function.value, dp: dp, onText: onText, offText: offText))
    }

    /// The timer body for one schedule: one point at `hour:minute` that sets
    /// `dpId` to `value`, repeating on `days` (empty = once).
    public static func body(category: String, hour: Int, minute: Int, days: Set<Int>, dpId: String,
                            value: TuyaJSON, timeZoneSeconds: Int, aliasName: String? = nil) -> TuyaTimerBody {
        TuyaTimerBody(
            category: category, loops: TuyaRepeatDays.encode(days),
            timeZone: TuyaScheduleClock.offset(seconds: timeZoneSeconds), aliasName: aliasName,
            instruct: [TuyaTimerInstruct(
                time: TuyaScheduleClock.format(hour: hour, minute: minute),
                functions: [TuyaTimerFunction(code: dpId, value: value)])])
    }

    /// The body that edits `item`: its first action becomes `dpId = value`;
    /// its other dp assignments, other timer points, name and category stay.
    public static func updateBody(for item: TuyaScheduleItem, hour: Int, minute: Int, days: Set<Int>,
                                  dpId: String, value: TuyaJSON, timeZoneSeconds: Int) -> TuyaTimerBody {
        var body = body(category: item.category, hour: hour, minute: minute, days: days, dpId: dpId,
                        value: value, timeZoneSeconds: timeZoneSeconds,
                        aliasName: item.aliasName.isEmpty ? nil : item.aliasName)
        let kept = item.functions.dropFirst().filter { $0.code != dpId }
        body.instruct[0].functions += kept
        body.instruct += item.otherPoints
        return body
    }
}
