import Foundation

/// Builds the Scheduler's lines from `SchedulerText`, the same on Mac, iPhone and iPad.
public struct ScheduleWording {
    private let calendar: Calendar
    private let locale: Locale

    public init(calendar: Calendar = .current, locale: Locale = .current) {
        self.calendar = calendar
        self.locale = locale
    }

    private func joined(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.joined(separator: SchedulerText.separator.string)
    }

    // MARK: - Times

    /// The clock time in the system's own format.
    public func time(_ time: ScheduleTime) -> String {
        calendar.date(from: time.clock).map(clock) ?? ""
    }

    private func clock(_ date: Date) -> String { format(date, date: .omitted) }

    private func format(_ date: Date, date dateStyle: Date.FormatStyle.DateStyle) -> String {
        date.formatted(Date.FormatStyle(date: dateStyle, time: .shortened, locale: locale, calendar: calendar,
                                        timeZone: calendar.timeZone))
    }

    /// Every day, once, a run ("Tue–Sat") or a list ("Mon, Wed").
    public func days(_ days: Set<Int>) -> String {
        let names = calendar.shortWeekdaySymbols
        guard !days.isEmpty else { return SchedulerText.once.string }
        guard days.count < names.count else { return SchedulerText.everyDay.string }
        let sorted = days.sorted()
        let words = sorted.map { names[ScheduleTime.calendarWeekday($0) - 1] }
        let first = 0, last = words.count - 1
        let isRun = last > 1 && sorted[last] - sorted[first] == last
        return isRun ? SchedulerText.dayRun(words[first], words[last])
            : words.joined(separator: SchedulerText.daySeparator.string)
    }

    // MARK: - Rows

    public func detail(_ row: ScheduleRow) -> String {
        joined([row.action.text, row.room, days(row.time.days)])
    }

    /// What the user should know about the row; nil when there is nothing.
    public func note(_ row: ScheduleRow) -> String? {
        let share = row.isPartial ? share(row.memberCount, of: row.memberTotal, unread: row.unreadCount) : nil
        let note = joined([row.note, share, row.hasNoOffTime ? SchedulerText.noOffTime.string : nil])
        return note.isEmpty ? nil : note
    }

    /// How many lights of a group hold a schedule; nil when all do.
    public func share(_ count: Int, of total: Int, unread: Int) -> String? {
        guard count < total else { return nil }
        return unread > 0 ? SchedulerText.lightsUnread(count, total, unread) : SchedulerText.onlyLights(count, total)
    }

    public func deleteMessage(_ row: ScheduleRow) -> String {
        let named = days(row.time.days)
        let isWord = row.time.days.isEmpty || row.time.days.count == calendar.shortWeekdaySymbols.count
        let when = isWord ? named.lowercased(with: locale) : named
        let clock = time(row.time)
        guard row.memberTotal > 1 else { return SchedulerText.deleteMessage(row.ownerName, row.action.text, clock, when) }
        let count = row.targets.count
        return count == 1 ? SchedulerText.deleteMessageLight(row.ownerName, row.action.text, clock, when)
            : SchedulerText.deleteMessageLights(row.ownerName, row.action.text, clock, when, count)
    }

    /// `failed` = the members a change did not reach.
    public func failure(_ failed: [String], of row: ScheduleRow) -> String {
        row.targets.count > 1 ? SchedulerText.failureLights(failed.count, row.targets.count) : SchedulerText.failure.string
    }

    /// Lost schedules are listed as they were, so they can be entered again.
    public func notice(_ notice: ScheduleNotice) -> String {
        let lost = notice.lost.map { ([SchedulerText.noticeLost($0.name)] + lines($0)).joined(separator: "\n") }
        return (lost + notice.outdated.map { SchedulerText.noticeOutdated($0) }).joined(separator: "\n\n")
    }

    public func noticeTitle(_ notice: ScheduleNotice?) -> String {
        (notice?.lost.isEmpty ?? true ? SchedulerText.noticeTitle : .noticeLostTitle).string
    }

    /// The lost schedules alone, to keep after the alert is closed; nil when none were lost.
    public func lostList(_ notice: ScheduleNotice) -> String? {
        guard !notice.lost.isEmpty else { return nil }
        return notice.lost.map { ([$0.name] + lines($0)).joined(separator: "\n") }.joined(separator: "\n\n")
    }

    private func lines(_ member: ScheduleMember) -> [String] { (member.slots ?? []).map(line) }

    private func line(_ slot: ScheduleSlot) -> String {
        joined([time(slot.time), slot.action.text, days(slot.time.days), slot.enabled ? nil : SchedulerText.paused.string])
    }

    /// The owner's name leads the row; a light of a group is named here.
    public func unreadDetail(_ member: UnreadMember) -> String {
        joined([member.name == member.ownerName ? nil : member.name, member.room,
                member.shownFrom.map { SchedulerText.shownFrom(moment($0)) } ?? SchedulerText.notKnown.string])
    }

    private func moment(_ date: Date) -> String {
        calendar.isDateInToday(date) ? clock(date) : format(date, date: .abbreviated)
    }

    // MARK: - Page

    /// The time and how many schedules, or the one schedule by name.
    public func next(_ next: ScheduleBoard.Next, now: Date) -> String {
        let when = moment(of: next.date, now: now)
        guard next.rows.count == 1, let row = next.rows.first else { return SchedulerText.nextMany(when, next.rows.count) }
        return SchedulerText.nextOne(when, row.ownerName, row.action.text)
    }

    private func moment(of date: Date, now: Date) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return clock(date) }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return SchedulerText.nextTomorrow(clock(date))
        }
        return SchedulerText.nextWeekday(calendar.shortWeekdaySymbols[calendar.component(.weekday, from: date) - 1], clock(date))
    }

    public func reading(_ progress: ScheduleCenter.Progress) -> String {
        SchedulerText.readProgress(progress.done, progress.total)
    }

    public func readAge(_ date: Date, now: Date) -> String {
        guard let minute = calendar.date(byAdding: .minute, value: 1, to: date), now >= minute else {
            return SchedulerText.readNow.string
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .short
        return SchedulerText.readAgo(formatter.localizedString(for: date, relativeTo: now))
    }
}
