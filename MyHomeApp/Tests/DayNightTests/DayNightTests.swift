import XCTest
@testable import DayNight

final class DayNightTests: XCTestCase {
    private func calendar(_ zone: String) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: zone)!
        return cal
    }

    private func date(_ cal: Calendar, _ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private let hours = DayHours(dictionary: ["dayStart": "07:00", "dayEnd": "19:00"])!

    func testPhaseBoundaries() {
        let cal = calendar("Asia/Singapore")
        XCTAssertEqual(hours.phase(at: date(cal, 2026, 12, 15, 6, 59), calendar: cal), .night)
        XCTAssertEqual(hours.phase(at: date(cal, 2026, 12, 15, 7, 0), calendar: cal), .day)
        XCTAssertEqual(hours.phase(at: date(cal, 2026, 12, 15, 18, 59), calendar: cal), .day)
        XCTAssertEqual(hours.phase(at: date(cal, 2026, 12, 15, 19, 0), calendar: cal), .night)
    }

    func testNextChange() {
        let cal = calendar("Asia/Singapore")
        XCTAssertEqual(hours.nextChange(after: date(cal, 2026, 12, 15, 6), calendar: cal), date(cal, 2026, 12, 15, 7))
        XCTAssertEqual(hours.nextChange(after: date(cal, 2026, 12, 15, 12), calendar: cal), date(cal, 2026, 12, 15, 19))
        XCTAssertEqual(hours.nextChange(after: date(cal, 2026, 12, 15, 20), calendar: cal), date(cal, 2026, 12, 16, 7))
        // Exactly on a boundary moves to the following one.
        XCTAssertEqual(hours.nextChange(after: date(cal, 2026, 12, 15, 7), calendar: cal), date(cal, 2026, 12, 15, 19))
    }

    func testParseFailures() {
        XCTAssertNil(DayHours(dictionary: ["dayStart": "07:00"]))
        XCTAssertNil(DayHours(dictionary: ["dayEnd": "19:00"]))
        XCTAssertNil(DayHours(dictionary: ["dayStart": "7am", "dayEnd": "19:00"]))
        XCTAssertNil(DayHours(dictionary: ["dayStart": "07:00", "dayEnd": "25:00"]))
        XCTAssertNil(DayHours(dictionary: ["dayStart": "07:60", "dayEnd": "19:00"]))
        XCTAssertNil(DayHours(dictionary: ["dayStart": "19:00", "dayEnd": "07:00"]))
        XCTAssertNil(DayHours(dictionary: ["dayStart": "07:00", "dayEnd": "07:00"]))
    }

    func testParseValues() {
        let parsed = DayHours(dictionary: ["dayStart": "6:30", "dayEnd": "18:45"])
        XCTAssertEqual(parsed?.startHour, 6)
        XCTAssertEqual(parsed?.startMinute, 30)
        XCTAssertEqual(parsed?.endHour, 18)
        XCTAssertEqual(parsed?.endMinute, 45)
    }

    func testSameInstantDiffersByZone() {
        let sg = calendar("Asia/Singapore")
        let ny = calendar("America/New_York")
        let instant = date(sg, 2026, 12, 15, 12)  // 23:00 the day before in New York
        XCTAssertEqual(hours.phase(at: instant, calendar: sg), .day)
        XCTAssertEqual(hours.phase(at: instant, calendar: ny), .night)
    }

    func testWallClockAcrossDaylightSavingChange() {
        // US clocks went forward on 2026-03-08 (02:00 -> 03:00); 07:00 and 19:00 stay wall-clock.
        let cal = calendar("America/New_York")
        let before = date(cal, 2026, 3, 7, 20)
        let next = hours.nextChange(after: before, calendar: cal)
        XCTAssertEqual(next, date(cal, 2026, 3, 8, 7))
        XCTAssertEqual(next.timeIntervalSince(before), 10 * 3600)  // 11 h of wall clock, minus the skipped hour
        XCTAssertEqual(hours.phase(at: next, calendar: cal), .day)
        XCTAssertEqual(hours.phase(at: next.addingTimeInterval(-60), calendar: cal), .night)
        XCTAssertEqual(hours.nextChange(after: next, calendar: cal), date(cal, 2026, 3, 8, 19))
    }
}
