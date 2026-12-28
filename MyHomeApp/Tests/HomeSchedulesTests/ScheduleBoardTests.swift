import XCTest
@testable import HomeSchedules

final class ScheduleBoardTests: XCTestCase {
    private let daily = Set(0...6)
    private let on = ScheduleAction(effect: .on, text: "On")
    private let off = ScheduleAction(effect: .off, text: "Off")

    private func slot(_ handle: String, _ hour: Int, _ action: ScheduleAction, minute: Int = 0,
                      enabled: Bool = true, days: Set<Int>? = nil) -> ScheduleSlot {
        ScheduleSlot(handle: handle, time: ScheduleTime(hour: hour, minute: minute, days: days ?? daily),
                     action: action, enabled: enabled)
    }

    private func group(_ members: ScheduleMember..., id: String = "g", room: String? = "Study") -> OwnerSchedules {
        OwnerSchedules(id: id, name: id, room: room, members: members)
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar
    }

    /// 2026-12-28 is a Monday.
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func testLightsOfAGroupWithTheSameTimerAreOneRowThatKeepsEachHandle() {
        let board = ScheduleBoard(owners: [group(
            ScheduleMember(id: "a", name: "A", slots: [slot("1", 19, on)]),
            ScheduleMember(id: "b", name: "B", slots: [slot("3", 19, on)]))])
        XCTAssertEqual(board.active.count, 1)
        XCTAssertEqual(board.active[0].targets, [.init(memberID: "a", handle: "1"), .init(memberID: "b", handle: "3")])
        XCTAssertFalse(board.active[0].isPartial)
    }

    func testLightsThatDisagreeAreSeparateRowsMarkedPartial() {
        let board = ScheduleBoard(owners: [group(
            ScheduleMember(id: "a", name: "A", slots: [slot("1", 19, on)]),
            ScheduleMember(id: "b", name: "B", slots: [slot("1", 19, on, enabled: false)]))])
        XCTAssertEqual(board.active.map(\.isPartial), [true])
        XCTAssertEqual(board.paused.map(\.isPartial), [true])
    }

    func testGroupsAreNeverMergedWithEachOther() {
        let member = ScheduleMember(id: "a", name: "A", slots: [slot("1", 19, on)])
        XCTAssertEqual(ScheduleBoard(owners: [group(member, id: "g1"), group(member, id: "g2")]).active.count, 2)
    }

    func testAnExactDuplicateInOneLightStaysVisible() {
        let board = ScheduleBoard(owners: [group(
            ScheduleMember(id: "a", name: "A", slots: [slot("1", 19, on), slot("2", 19, on)]))])
        XCTAssertEqual(board.active.count, 2)
        XCTAssertEqual(Set(board.active.map(\.id)).count, 2)
    }

    func testNoOffTimeIsSaidOnlyWhenItIsTrueAndKnown() {
        let endless = ScheduleMember(id: "a", name: "A", slots: [slot("1", 19, on)])
        let ended = ScheduleMember(id: "b", name: "B", slots: [slot("1", 19, on), slot("2", 7, off, minute: 10)])
        let pausedOff = ScheduleMember(id: "c", name: "C", slots: [slot("1", 19, on), slot("2", 23, off, enabled: false)])
        let silent = ScheduleMember(id: "d", name: "D", slots: nil)
        func flags(_ members: ScheduleMember...) -> [Bool] {
            ScheduleBoard(owners: [OwnerSchedules(id: "g", name: "g", room: nil, members: members)])
                .active.filter { $0.action.effect == .on }.map(\.hasNoOffTime)
        }
        XCTAssertEqual(flags(endless), [true])
        XCTAssertEqual(flags(ended), [false])
        XCTAssertEqual(flags(pausedOff), [true])
        XCTAssertEqual(flags(ended, endless), [true])
        XCTAssertEqual(flags(endless, silent), [false])
    }

    func testAMemberThatWasNotReadIsNamedAndNeverCountsAsEmpty() {
        let board = ScheduleBoard(owners: [group(
            ScheduleMember(id: "a", name: "A", slots: []),
            ScheduleMember(id: "b", name: "B", slots: nil, missedLastRead: true),
            ScheduleMember(id: "c", name: "C", slots: [slot("1", 19, on)], missedLastRead: true, readAt: date(28, 18)))])
        XCTAssertEqual(board.unread.map(\.id), ["b", "c"])
        XCTAssertEqual(board.unread.map(\.shownFrom), [nil, date(28, 18)])
        XCTAssertEqual(board.active.map(\.unreadCount), [2])
        XCTAssertEqual(board.active.count, 1)
    }

    func testRowsAreInClockOrder() {
        let board = ScheduleBoard(owners: [group(
            ScheduleMember(id: "a", name: "A", slots: [slot("1", 19, on), slot("2", 7, off, minute: 10), slot("3", 7, off, minute: 5)]))])
        XCTAssertEqual(board.active.map(\.time.minute), [5, 10, 0])
    }

    func testNextSkipsPausedAndOneOffRowsAndRollsOverMidnight() {
        let owners = [group(ScheduleMember(id: "a", name: "A", slots: [
            slot("1", 19, on), slot("2", 7, off, minute: 10),
            slot("3", 20, on, enabled: false), slot("4", 21, on, days: [])]))]
        let board = ScheduleBoard(owners: owners)
        XCTAssertEqual(board.next(after: date(28, 18, 55), calendar: calendar)?.date, date(28, 19))
        XCTAssertEqual(board.next(after: date(28, 19), calendar: calendar)?.date, date(29, 7, 10))
    }

    func testNextCarriesEveryRowOfThatMoment() {
        let slots = [slot("1", 19, on)]
        let board = ScheduleBoard(owners: [
            group(ScheduleMember(id: "a", name: "A", slots: slots), id: "master back"),
            group(ScheduleMember(id: "b", name: "B", slots: slots), id: "Master room Curtain")])
        XCTAssertEqual(board.next(after: date(28, 18), calendar: calendar)?.rows.map(\.ownerName),
                       ["master back", "Master room Curtain"])
    }

    func testNextUsesTheRightWeekday() {
        let tuesday = ScheduleTime(hour: 4, minute: 0, days: [1])
        XCTAssertEqual(tuesday.next(after: date(28, 5), calendar: calendar), date(29, 4))
        let sunday = ScheduleTime(hour: 4, minute: 0, days: [6])
        XCTAssertEqual(sunday.next(after: date(21, 5), calendar: calendar), date(27, 4))
    }

    func testRoomFilterAndRoomList() {
        let slots = [slot("1", 19, on)]
        let owners = [group(ScheduleMember(id: "a", name: "A", slots: slots), id: "g1", room: "Study"),
                      group(ScheduleMember(id: "b", name: "B", slots: slots), id: "g2", room: "Guest"),
                      group(ScheduleMember(id: "c", name: "C", slots: []), id: "g3", room: "Kitchen")]
        XCTAssertEqual(ScheduleBoard(owners: owners, room: "Guest").active.map(\.ownerID), ["g2"])
        XCTAssertEqual(ScheduleBoard.rooms(owners), ["Guest", "Study"])
    }
}
