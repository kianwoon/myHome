import XCTest
@testable import HomeSchedules

final class ScheduleWordingTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()
    private var words: ScheduleWording { ScheduleWording(calendar: calendar, locale: Locale(identifier: "en_GB")) }
    private let on = ScheduleAction(effect: .on, text: "On")

    private func slot(_ hour: Int, days: Set<Int> = Set(0...6)) -> ScheduleSlot {
        ScheduleSlot(handle: "1", time: ScheduleTime(hour: hour, minute: 0, days: days), action: on, enabled: true)
    }

    private func owner(_ name: String, _ members: [ScheduleMember], homeOnly: Bool = false) -> OwnerSchedules {
        OwnerSchedules(id: name, name: name, room: "Study", homeNetworkOnly: homeOnly, members: members)
    }

    private func date(_ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    func testEveryKeyIsInTheTable() {
        for key in SchedulerText.allCases { XCTAssertNotEqual(key.string, key.rawValue) }
    }

    func testDays() {
        XCTAssertEqual(words.days(Set(0...6)), "Every day")
        XCTAssertEqual(words.days([]), "Once")
        XCTAssertEqual(words.days([1, 2, 3, 4, 5]), "Tue–Sat")
        XCTAssertEqual(words.days([0, 2]), "Mon, Wed")
        XCTAssertEqual(words.days([6]), "Sun")
    }

    func testAPartialRowSaysWhetherTheOtherLightWasRead() throws {
        let a = ScheduleMember(id: "a", name: "A", slots: [slot(19)])
        let empty = ScheduleBoard(owners: [owner("g", [a, ScheduleMember(id: "b", name: "B", slots: [])])])
        XCTAssertEqual(words.note(try XCTUnwrap(empty.active.first)), "Only 1 of 2 lights · No off time")
        let unknown = ScheduleBoard(owners: [owner("g", [a, ScheduleMember(id: "b", name: "B", slots: nil)])])
        XCTAssertEqual(words.note(try XCTUnwrap(unknown.active.first)), "1 of 2 lights · 1 not read")
    }

    func testNextNamesOneScheduleAndCountsSeveral() throws {
        let one = ScheduleBoard(owners: [owner("Fan", [ScheduleMember(id: "a", name: "Fan", slots: [slot(19)])])])
        let today = try XCTUnwrap(one.next(after: date(28, 18), calendar: calendar))
        XCTAssertEqual(words.next(today, now: date(28, 18)), "Next: 19:00 · Fan · On")
        let later = try XCTUnwrap(one.next(after: date(28, 20), calendar: calendar))
        XCTAssertEqual(words.next(later, now: date(28, 20)), "Next: tomorrow 19:00 · Fan · On")
        let two = ScheduleBoard(owners: ["x", "y"].map { owner($0, [ScheduleMember(id: $0, name: $0, slots: [slot(19)])]) })
        let both = try XCTUnwrap(two.next(after: date(28, 18), calendar: calendar))
        XCTAssertEqual(words.next(both, now: date(28, 18)), "Next: 19:00 · 2 schedules")
    }

    func testDeleteNamesDeviceTimeAndDays() throws {
        let fan = ScheduleBoard(owners: [owner("Fan", [ScheduleMember(id: "a", name: "Fan", slots: [slot(8)])])])
        XCTAssertEqual(words.time(slot(19).time), "19:00")
        let clock = words.time(slot(8).time)  // the system's own format
        XCTAssertEqual(words.deleteMessage(try XCTUnwrap(fan.active.first)), "Fan: On at \(clock), every day. This cannot be undone.")
        let half = ScheduleBoard(owners: [owner("g", [ScheduleMember(id: "a", name: "A", slots: [slot(8, days: [1])]),
                                                      ScheduleMember(id: "b", name: "B", slots: [])])])
        XCTAssertEqual(words.deleteMessage(try XCTUnwrap(half.active.first)),
                       "g: On at \(clock), Tue. It will be removed from 1 light. This cannot be undone.")
    }

    func testAwayOnlyWhenNoHomeDeviceAnswered() {
        let missed = ScheduleMember(id: "a", name: "A", slots: [slot(8)], missedLastRead: true)
        let read = ScheduleMember(id: "b", name: "B", slots: [])
        let plug = owner("Plug", [ScheduleMember(id: "p", name: "Plug", slots: [])])
        XCTAssertTrue(ScheduleBoard(owners: [plug, owner("g", [missed], homeOnly: true)]).seemsAway)
        XCTAssertFalse(ScheduleBoard(owners: [plug, owner("g", [missed, read], homeOnly: true)]).seemsAway)
        XCTAssertFalse(ScheduleBoard(owners: [plug]).seemsAway)
        XCTAssertFalse(ScheduleBoard(owners: [owner("g", [ScheduleMember(id: "a", name: "A", slots: nil)], homeOnly: true)]).seemsAway)
        let lostPlug = owner("Plug", [ScheduleMember(id: "p", name: "Plug", slots: nil, missedLastRead: true)])
        XCTAssertEqual(ScheduleBoard(owners: [lostPlug, owner("g", [missed], homeOnly: true)]).unread.map(\.id), ["p"])
    }
}
