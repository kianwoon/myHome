import Foundation

/// When a schedule fires: a clock time and weekdays, Monday first (0...6); no days = once.
public struct ScheduleTime: Hashable, Codable, Sendable {
    public let hour: Int
    public let minute: Int
    public let days: Set<Int>

    public init(hour: Int, minute: Int, days: Set<Int>) {
        self.hour = hour
        self.minute = minute
        self.days = days
    }

    var clock: DateComponents { DateComponents(hour: hour, minute: minute, second: 0) }

    /// The first time it fires after `date`; nil for a one-off, whose date the sources do not give.
    public func next(after date: Date, calendar: Calendar) -> Date? {
        days.compactMap { day in
            var match = clock
            match.weekday = Self.calendarWeekday(day)
            return calendar.nextDate(after: date, matching: match, matchingPolicy: .nextTime)
        }.min()
    }

    /// Calendar numbers Sunday as 1; the schedule sources count from Monday = 0.
    static func calendarWeekday(_ mondayFirst: Int) -> Int {
        let weekdays = 7
        return (mondayFirst + 1) % weekdays + 1
    }
}

/// What a schedule does. The words come from the host app, which knows the device's controls.
public struct ScheduleAction: Hashable, Codable, Sendable {
    public enum Effect: String, Codable, Sendable { case on, off, other }

    public let effect: Effect
    public let text: String

    /// Nil when it is not an on/off action.
    public var isOn: Bool? { effect == .other ? nil : effect == .on }

    public init(effect: Effect, text: String) {
        self.effect = effect
        self.text = text
    }
}

/// One stored schedule of one member, with the handle its source needs to change it.
public struct ScheduleSlot: Hashable, Codable, Sendable {
    public let handle: String
    public let time: ScheduleTime
    public let action: ScheduleAction
    public let enabled: Bool
    /// False for a slot this app can show but not rewrite.
    public let editable: Bool

    public init(handle: String, time: ScheduleTime, action: ScheduleAction, enabled: Bool, editable: Bool = true) {
        self.handle = handle
        self.time = time
        self.action = action
        self.enabled = enabled
        self.editable = editable
    }

    func with(enabled: Bool) -> ScheduleSlot {
        ScheduleSlot(handle: handle, time: time, action: action, enabled: enabled, editable: editable)
    }

    func with(handle: String) -> ScheduleSlot {
        ScheduleSlot(handle: handle, time: time, action: action, enabled: enabled, editable: editable)
    }

    /// The same schedule, whatever its handle.
    func isSame(as other: ScheduleSlot) -> Bool { with(handle: other.handle) == other }

    func with(_ edit: LightScheduleEdit) -> ScheduleSlot {
        ScheduleSlot(handle: handle, time: edit.time, action: edit.action ?? action, enabled: enabled, editable: editable)
    }
}

/// What the light editor collects. `action` nil keeps the stored one.
public struct LightScheduleEdit: Equatable, Sendable {
    public let time: ScheduleTime
    public let action: ScheduleAction?

    public init(time: ScheduleTime, action: ScheduleAction?) {
        self.time = time
        self.action = action
    }
}

/// One physical device behind an owner. `slots` nil = its schedules were never read,
/// which is not the same as having none.
public struct ScheduleMember: Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let slots: [ScheduleSlot]?
    /// The latest read got no answer; `slots`, if any, are from an earlier read.
    public let missedLastRead: Bool
    /// When `slots` were read.
    public let readAt: Date?

    public init(id: String, name: String, slots: [ScheduleSlot]?, missedLastRead: Bool = false, readAt: Date? = nil) {
        self.id = id
        self.name = name
        self.slots = slots
        self.missedLastRead = missedLastRead
        self.readAt = readAt
    }

    /// What it holds now is not known: it did not answer, or was not asked yet.
    var isUnread: Bool { slots == nil || missedLastRead }
}

/// A device or a named light group, as the rest of the app shows it, with its members.
public struct OwnerSchedules: Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let room: String?
    /// Something every row of this owner must say.
    public let note: String?
    /// Its members answer only on the home network.
    public let homeNetworkOnly: Bool
    public let members: [ScheduleMember]

    public init(id: String, name: String, room: String?, note: String? = nil, homeNetworkOnly: Bool = false,
                members: [ScheduleMember]) {
        self.id = id
        self.name = name
        self.room = room
        self.note = note
        self.homeNetworkOnly = homeNetworkOnly
        self.members = members
    }

    var unreadCount: Int { members.filter(\.isUnread).count }
}
