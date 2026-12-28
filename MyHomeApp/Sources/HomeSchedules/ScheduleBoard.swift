import Foundation

/// One line of the Scheduler: one time of one owner.
public struct ScheduleRow: Identifiable, Hashable, Sendable {
    /// A member's slot behind this row, for writing.
    public struct Target: Hashable, Sendable {
        public let memberID: String
        public let handle: String
    }

    public let ownerID: String
    public let ownerName: String
    public let room: String?
    public let time: ScheduleTime
    public let action: ScheduleAction
    public let enabled: Bool
    public let editable: Bool
    public let targets: [Target]
    /// Members that have this schedule, of all the owner's members.
    public let memberCount: Int
    public let memberTotal: Int
    /// Members whose latest read got no answer: they may hold a schedule that is not shown.
    public let unreadCount: Int
    public let note: String?
    /// Switches on, and nothing switches at least one of its members off again.
    public let hasNoOffTime: Bool

    public var id: String { ([ownerID] + targets.map { $0.memberID + "/" + $0.handle }).joined(separator: "|") }
    public var isPartial: Bool { memberCount < memberTotal }
}

/// A member whose latest read got no answer.
public struct UnreadMember: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let ownerName: String
    public let room: String?
    /// When the rows still shown for it were read; nil = it was never read.
    public let shownFrom: Date?
}

/// Everything the Scheduler page shows, built from the owners' schedules.
public struct ScheduleBoard: Equatable, Sendable {
    public struct Next: Equatable, Sendable {
        public let date: Date
        /// Every row that runs at that moment.
        public let rows: [ScheduleRow]
    }

    public let active: [ScheduleRow]
    public let paused: [ScheduleRow]
    public let unread: [UnreadMember]
    /// None of the devices that answer only at home did: most likely this device is elsewhere.
    public let seemsAway: Bool
    /// Nothing to list, and every device answered so.
    public var isEmpty: Bool { active.isEmpty && paused.isEmpty && unread.isEmpty && !seemsAway }

    public init(owners: [OwnerSchedules], room: String? = nil) {
        let shown = room.map { room in owners.filter { $0.room == room } } ?? owners
        let rows = shown.flatMap(Self.rows).sorted(by: Self.precedes)
        let atHome = shown.filter(\.homeNetworkOnly).flatMap(\.members)
        let away = !atHome.isEmpty && atHome.allSatisfy(\.missedLastRead)
        seemsAway = away
        active = rows.filter(\.enabled)
        paused = rows.filter { !$0.enabled }
        // Away, one line speaks for all the devices that answer only at home.
        unread = shown.filter { !(away && $0.homeNetworkOnly) }.flatMap(Self.unread).sorted { Self.isBefore(($0.ownerName, $0.name), ($1.ownerName, $1.name)) }
    }

    /// The soonest active rows. One-offs are left out: their date is not known.
    public func next(after date: Date, calendar: Calendar) -> Next? {
        let due = active.compactMap { row in row.time.next(after: date, calendar: calendar).map { (date: $0, row: row) } }
        guard let first = due.map(\.date).min() else { return nil }
        return Next(date: first, rows: due.filter { $0.date == first }.map(\.row))
    }

    /// Rooms that have something to show, for the filter.
    public static func rooms(_ owners: [OwnerSchedules]) -> [String] {
        let used = owners.filter { !rows($0).isEmpty || !unread($0).isEmpty }.compactMap(\.room)
        return Set(used).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - One owner

    /// What makes two members' slots the same row.
    private struct Key: Hashable {
        let time: ScheduleTime
        let action: ScheduleAction
        let enabled: Bool
        let editable: Bool
        /// 0 for a member's first such slot, 1 for an exact repeat, so a duplicate stays visible.
        let repetition: Int
    }

    private static func rows(_ owner: OwnerSchedules) -> [ScheduleRow] {
        var targets: [Key: [ScheduleRow.Target]] = [:]
        for member in owner.members {
            var seen: [Key: Int] = [:]
            for slot in member.slots ?? [] {
                let first = Key(time: slot.time, action: slot.action, enabled: slot.enabled,
                                editable: slot.editable, repetition: 0)
                let count = seen[first, default: 0]
                seen[first] = count + 1
                let key = Key(time: slot.time, action: slot.action, enabled: slot.enabled,
                              editable: slot.editable, repetition: count)
                targets[key, default: []].append(.init(memberID: member.id, handle: slot.handle))
            }
        }
        let endless = membersWithoutOff(owner)
        return targets.map { key, targets in
            ScheduleRow(
                ownerID: owner.id, ownerName: owner.name, room: owner.room, time: key.time, action: key.action,
                enabled: key.enabled, editable: key.editable, targets: targets,
                memberCount: targets.count, memberTotal: owner.members.count,
                unreadCount: owner.unreadCount, note: owner.note,
                hasNoOffTime: key.enabled && key.action.effect == .on
                    && targets.contains { endless.contains($0.memberID) })
        }
    }

    /// Members with no active off. Empty while any member is unread: then it is not known.
    private static func membersWithoutOff(_ owner: OwnerSchedules) -> Set<String> {
        guard owner.unreadCount == 0 else { return [] }
        return Set(owner.members.filter { member in
            !(member.slots ?? []).contains { $0.enabled && $0.action.effect == .off }
        }.map(\.id))
    }

    private static func unread(_ owner: OwnerSchedules) -> [UnreadMember] {
        owner.members.filter(\.missedLastRead).map {
            UnreadMember(id: $0.id, name: $0.name, ownerName: owner.name, room: owner.room,
                         shownFrom: $0.slots == nil ? nil : $0.readAt)
        }
    }

    /// Clock order; the same time by room, then name.
    private static func precedes(_ lhs: ScheduleRow, _ rhs: ScheduleRow) -> Bool {
        let left = (lhs.time.hour, lhs.time.minute), right = (rhs.time.hour, rhs.time.minute)
        if left != right { return left < right }
        if lhs.room != rhs.room || lhs.ownerName != rhs.ownerName {
            return isBefore((lhs.room ?? "", lhs.ownerName), (rhs.room ?? "", rhs.ownerName))
        }
        return lhs.id < rhs.id
    }

    private static func isBefore(_ lhs: (String, String), _ rhs: (String, String)) -> Bool {
        let first = lhs.0.localizedCaseInsensitiveCompare(rhs.0)
        if first != .orderedSame { return first == .orderedAscending }
        return lhs.1.localizedCaseInsensitiveCompare(rhs.1) == .orderedAscending
    }
}
