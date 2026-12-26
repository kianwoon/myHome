import Foundation
import XCTest
@testable import TuyaCloud

/// Weekday mask, clock text, timer body and action wording: pure, offline.
final class TuyaScheduleTests: XCTestCase {
    private func spec(_ json: String) throws -> TuyaProductSpec {
        TuyaProductSpec.normalise(try TuyaJSON.parse(Data(json.utf8)).items)
    }

    private let english = Locale.Language(identifier: "en")

    func testRepeatDaysEncodeMondayFirst() {
        XCTAssertEqual(TuyaRepeatDays.encode([]), "0000000")
        XCTAssertEqual(TuyaRepeatDays.encode([0, 2]), "1010000")
        XCTAssertEqual(TuyaRepeatDays.encode(Set(0..<7)), "1111111")
        XCTAssertEqual(TuyaRepeatDays.encode([6, 9, -1]), "0000001")
    }

    func testRepeatDaysDecodeRoundTrip() {
        XCTAssertEqual(TuyaRepeatDays.decode("1010000"), [0, 2])
        XCTAssertEqual(TuyaRepeatDays.decode("0000000"), [])
        XCTAssertEqual(TuyaRepeatDays.decode(""), [])
        for days in [Set<Int>(), [3], [0, 6], Set(0..<7)] {
            XCTAssertEqual(TuyaRepeatDays.decode(TuyaRepeatDays.encode(days)), days)
        }
    }

    func testCalendarWeekdayMapsToMondayFirstIndex() {
        XCTAssertEqual(TuyaRepeatDays.index(forCalendarWeekday: 2), 0)
        XCTAssertEqual(TuyaRepeatDays.index(forCalendarWeekday: 7), 5)
        XCTAssertEqual(TuyaRepeatDays.index(forCalendarWeekday: 1), 6)
        XCTAssertEqual(TuyaRepeatDays.orderedIndexes(firstWeekday: 1), [6, 0, 1, 2, 3, 4, 5])
        XCTAssertEqual(TuyaRepeatDays.orderedIndexes(firstWeekday: 2), [0, 1, 2, 3, 4, 5, 6])
    }

    func testShortNamesFollowTheCalendarLocale() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        XCTAssertEqual(TuyaRepeatDays.shortNames(calendar: calendar),
                       ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
    }

    func testSummaryOnceEveryDayAndNames() {
        let names = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]
        func summary(_ days: Set<Int>, order: [Int] = Array(0..<7)) -> String {
            TuyaRepeatDays.summary(days, names: names, order: order, everyDay: "All", once: "Once", separator: "/")
        }
        XCTAssertEqual(summary([]), "Once")
        XCTAssertEqual(summary(Set(0..<7)), "All")
        XCTAssertEqual(summary([2, 0]), "Mo/We")
        XCTAssertEqual(summary([6, 0], order: [6, 0, 1, 2, 3, 4, 5]), "Su/Mo")
    }

    func testClockFormatParseAndOffset() {
        XCTAssertEqual(TuyaScheduleClock.format(hour: 7, minute: 5), "07:05")
        XCTAssertEqual(TuyaScheduleClock.parse("07:05")?.hour, 7)
        XCTAssertEqual(TuyaScheduleClock.parse("23:59")?.minute, 59)
        XCTAssertNil(TuyaScheduleClock.parse("24:00"))
        XCTAssertNil(TuyaScheduleClock.parse("7"))
        XCTAssertEqual(TuyaScheduleClock.offset(seconds: 8 * 3600), "+08:00")
        XCTAssertEqual(TuyaScheduleClock.offset(seconds: -(5 * 3600 + 1800)), "-05:30")
        XCTAssertEqual(TuyaScheduleClock.offset(seconds: 0), "+00:00")
    }

    func testBodyCarriesLoopsTimeZoneAndOneFunction() {
        let body = TuyaScheduleAction.body(
            category: "cat", hour: 6, minute: 30, days: [0, 4], dpId: "1", value: .bool(true),
            timeZoneSeconds: 3600, aliasName: "n")
        XCTAssertEqual(body.category, "cat")
        XCTAssertEqual(body.loops, "1000100")
        XCTAssertEqual(body.timeZone, "+01:00")
        XCTAssertEqual(body.aliasName, "n")
        XCTAssertEqual(body.instruct, [TuyaTimerInstruct(
            time: "06:30", functions: [TuyaTimerFunction(code: "1", value: .bool(true))])])
        XCTAssertEqual(body.instructJSON(), "[{\"time\":\"06:30\",\"dps\":{\"1\":true}}]")
    }

    func testUpdateBodyKeepsOtherFunctionsPointsAndName() throws {
        let timer = TuyaTimer(time: "08:00", loops: "1000000", status: .int(1), aliasName: "Morning",
                              functions: [TuyaTimerFunction(code: "1", value: .bool(true)),
                                          TuyaTimerFunction(code: "20", value: .int(5))])
        let later = TuyaTimer(time: "09:00", loops: "1000000", status: .int(1), aliasName: "",
                              functions: [TuyaTimerFunction(code: "1", value: .bool(false))])
        let entry = TuyaTimerEntry(category: TuyaTimerCategory(category: .string("c"), status: .int(1)),
                                   groups: [TuyaTimerGroup(id: "g", timers: [timer, later])])
        let item = try XCTUnwrap(TuyaScheduleItem.items(from: [entry]).first)
        let body = TuyaScheduleAction.updateBody(for: item, hour: 7, minute: 15, days: [1], dpId: "4",
                                                 value: .string("x"), timeZoneSeconds: 0)
        XCTAssertEqual(body.category, "c")
        XCTAssertEqual(body.aliasName, "Morning")
        XCTAssertEqual(body.loops, "0100000")
        XCTAssertEqual(body.instruct.map(\.time), ["07:15", "09:00"])
        XCTAssertEqual(body.instruct[0].functions.map(\.code), ["4", "20"])
        // Choosing the dp a later function already uses does not duplicate it.
        let same = TuyaScheduleAction.updateBody(for: item, hour: 7, minute: 15, days: [], dpId: "20",
                                                 value: .int(9), timeZoneSeconds: 0)
        XCTAssertEqual(same.instruct[0].functions, [TuyaTimerFunction(code: "20", value: .int(9))])
    }

    func testOnceBodyIsAllZeroLoops() {
        let body = TuyaScheduleAction.body(
            category: "cat", hour: 0, minute: 0, days: [], dpId: "2", value: .int(3), timeZoneSeconds: 0)
        XCTAssertEqual(body.loops, "0000000")
    }

    func testDescribeBooleanEnumAndValueByDpId() throws {
        let product = try spec("""
        [{"id": 1, "code": "main_power", "name": "Power", "property": {"type": "bool"}},
         {"id": 4, "code": "work_mode", "name": "Mode", "property": {"type": "enum", "range": ["eco_mode", "boost"]}},
         {"id": 7, "code": "temp_set", "name": "Target", "property":
            {"type": "value", "min": 0, "max": 400, "scale": 1, "step": 5, "unit": "C"}}]
        """)
        func text(_ code: String, _ value: TuyaJSON) -> TuyaScheduleActionText {
            TuyaScheduleAction.describe(TuyaTimerFunction(code: code, value: value), spec: product,
                                        onText: "On", offText: "Off", readerLanguage: english)
        }
        XCTAssertEqual(text("1", .bool(false)), TuyaScheduleActionText(label: "Power", value: "Off"))
        XCTAssertEqual(text("4", .string("eco_mode")), TuyaScheduleActionText(label: "Mode", value: "Eco mode"))
        XCTAssertEqual(text("7", .int(215)), TuyaScheduleActionText(label: "Target", value: "21.5 C"))
        // The code also resolves when a timer stores it instead of the id.
        XCTAssertEqual(text("work_mode", .string("boost")).label, "Mode")
    }

    func testDescribeSaysACountdownAsALengthOfTime() throws {
        let product = try spec("""
        [{"id": 9, "code": "countdown_1", "name": "Countdown 1", "property":
            {"type": "value", "min": 0, "max": 86400, "scale": 0, "step": 1, "unit": "s"}},
         {"id": 64, "code": "fan_countdown_left", "name": "Left", "property":
            {"type": "value", "min": 0, "max": 8, "scale": 0, "step": 1, "unit": "H"}}]
        """)
        func text(_ code: String, _ value: TuyaJSON) -> TuyaScheduleActionText {
            TuyaScheduleAction.describe(TuyaTimerFunction(code: code, value: value), spec: product,
                                        onText: "On", offText: "Off", readerLanguage: english)
        }
        XCTAssertEqual(text("9", .int(1530)), TuyaScheduleActionText(label: "Countdown", value: "25 min 30 s"))
        XCTAssertEqual(text("9", .int(0)).value, "Off")
        XCTAssertEqual(text("64", .int(3)), TuyaScheduleActionText(label: "Left", value: "3 H"))
    }

    func testDescribeWithoutSpecFallsBackToReadableCodeAndRawValue() {
        func text(_ value: TuyaJSON) -> TuyaScheduleActionText {
            TuyaScheduleAction.describe(TuyaTimerFunction(code: "fan_speed", value: value), spec: nil,
                                        onText: "On", offText: "Off", readerLanguage: english)
        }
        XCTAssertEqual(text(.bool(true)), TuyaScheduleActionText(label: "Fan speed", value: "On"))
        XCTAssertEqual(text(.int(3)).value, "3")
        XCTAssertEqual(text(.string("high_speed")).value, "High speed")
    }

    func testItemsFlattenGroupsSortedAndStatusDecoded() throws {
        func timer(_ time: String, _ status: TuyaJSON) -> TuyaTimer {
            TuyaTimer(time: time, loops: "1000000", status: status, aliasName: "",
                      functions: [TuyaTimerFunction(code: "1", value: .bool(true))])
        }
        let entry = TuyaTimerEntry(
            category: TuyaTimerCategory(category: .string("c1"), status: .int(1)),
            groups: [TuyaTimerGroup(id: "b", timers: [timer("22:00", .int(0))]),
                     TuyaTimerGroup(id: "a", timers: [timer("08:15", .int(1))]),
                     TuyaTimerGroup(id: "empty", timers: [])])
        let items = TuyaScheduleItem.items(from: [entry])
        XCTAssertEqual(items.map(\.groupId), ["a", "b"])
        XCTAssertEqual(items.map(\.enabled), [true, false])
        XCTAssertEqual(items[0].id, "c1/a")
        XCTAssertEqual(items[0].days, [0])
        XCTAssertTrue(TuyaScheduleItem.isEnabled(.bool(true)))
        XCTAssertFalse(TuyaScheduleItem.isEnabled(.string("0")))
    }
}
