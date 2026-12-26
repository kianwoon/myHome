import XCTest
@testable import PlugTimer

final class PlugTimerTests: XCTestCase {
    private let day = 86400

    func testAnyLengthSplitsAndComesBackUnchanged() {
        for seconds in [0, 1, 59, 60, 1500, 3661, 65535, day] {
            XCTAssertEqual(TimerDuration(seconds: seconds, maxSeconds: day).total, seconds)
        }
    }

    func testLengthsOutsideTheLimitAreRefusedAndDoNotOverflow() {
        var entry = TimerDuration(seconds: 0, maxSeconds: InchingSetting.maxSeconds)
        entry.hours = 18
        entry.minutes = 13
        XCTAssertNil(entry.total)
        XCTAssertEqual(entry.limited.total, InchingSetting.maxSeconds)
        entry.hours = .max
        XCTAssertNil(entry.total)
        entry = TimerDuration(seconds: 60, maxSeconds: day)
        entry.secondsPart = -5
        XCTAssertNil(entry.total)
    }

    func testMinutesTypedAboveAnHourStillCount() {
        var entry = TimerDuration(seconds: 0, maxSeconds: day)
        entry.minutes = 90
        XCTAssertEqual(entry.total, 5400)
    }

    func testWheelsOfferOnlyWhatFitsAtTheTopHour() {
        let full = TimerDuration(seconds: day, maxSeconds: day)
        XCTAssertEqual(full.hourChoices, 0...24)
        XCTAssertEqual(full.minuteChoices, 0...0)
        XCTAssertEqual(full.secondChoices, 0...0)
        let autoOff = TimerDuration(seconds: 65535, maxSeconds: 65535)
        XCTAssertEqual(autoOff.minuteChoices, 0...12)
        XCTAssertEqual(autoOff.secondChoices, 0...15)
        XCTAssertEqual(TimerDuration(seconds: 60, maxSeconds: day).minuteChoices, 0...59)
    }

    func testTextKeepsSeconds() {
        let expected = [0: "0 s", 45: "45 s", 90: "1 min 30 s", 1500: "25 min", 3600: "1h", 3900: "1h 5m",
                        3630: "1h 30s", 65535: "18h 12m 15s"]
        for (seconds, text) in expected { XCTAssertEqual(TimerDuration.text(seconds), text) }
    }

    func testZeroSwitchesACountdownOffButIsNoAutoOffLength() {
        let zero = TimerDuration(seconds: 0, maxSeconds: day)
        XCTAssertEqual(TimerRule.countdown(maxSeconds: day).accepted(zero), 0)
        XCTAssertNil(TimerRule.autoOff.accepted(zero))
    }

    func testQuickChoicesStayUnderTheMaximumAndKeepTheCurrentLength() {
        XCTAssertEqual(TimerRule.countdown(maxSeconds: 3600).presets, [0, 900, 1800, 3600])
        XCTAssertEqual(TimerRule.autoOff.choices(including: 60), TimerRule.autoOff.presets)
        XCTAssertEqual(TimerRule.autoOff.choices(including: 2580).last, 2580)
    }

    func testOnlyACountdownInSecondsIsATimer() {
        XCTAssertTrue(Countdown.isSeconds(code: "countdown_1", unit: "s"))
        XCTAssertFalse(Countdown.isSeconds(code: "fan_countdown_left", unit: "H"))
        XCTAssertFalse(Countdown.isSeconds(code: "bright_value", unit: "s"))
        XCTAssertEqual(Countdown.title(code: "countdown_1"), "Countdown")
        XCTAssertEqual(Countdown.title(code: "countdown_2"), "Countdown 2")
        XCTAssertEqual(Countdown.title(code: "countdown_usb1"), "Countdown usb1")
        XCTAssertTrue(Countdown.isSeconds(code: "countdown_1", unit: nil))
    }

    func testAnUnreadableAutoOffValueIsNotReplaced() {
        XCTAssertTrue(InchingSetting.canReplace(""))
        XCTAssertTrue(InchingSetting.canReplace("AQoU"))
        XCTAssertFalse(InchingSetting.canReplace("01001E"))
        XCTAssertFalse(InchingSetting.canReplace("!!"))
    }

    func testARunningCountdownCountsAsTaken() {
        XCTAssertTrue(Countdown.shows(sent: 1500, reported: 1500, elapsed: 0))
        XCTAssertTrue(Countdown.shows(sent: 1500, reported: 1497, elapsed: 3))
        XCTAssertFalse(Countdown.shows(sent: 1500, reported: 1400, elapsed: 3))
        XCTAssertFalse(Countdown.shows(sent: 1500, reported: 3600, elapsed: 3))
        XCTAssertFalse(Countdown.shows(sent: 1500, reported: 0, elapsed: 3), "off is not a running countdown")
        XCTAssertTrue(Countdown.shows(sent: 0, reported: 0, elapsed: 3))
        XCTAssertFalse(Countdown.shows(sent: 0, reported: 900, elapsed: 3))
    }

    func testZeroNeverProvesACountdownButMayMeanItEnded() {
        XCTAssertFalse(Countdown.shows(sent: 60, reported: 0, elapsed: 75))
        XCTAssertTrue(Countdown.shows(sent: 60, reported: 1, elapsed: 75))
        XCTAssertTrue(Countdown.mayHaveEnded(sent: 5, reported: 0, elapsed: 6))
        XCTAssertFalse(Countdown.mayHaveEnded(sent: 1500, reported: 0, elapsed: 6), "it was never taken: send it again")
        XCTAssertFalse(Countdown.mayHaveEnded(sent: 0, reported: 0, elapsed: 6))
    }

    func testSwitchingAutoOffKeepsItsLength() throws {
        let held = InchingSetting(enabled: false, seconds: 2580)
        XCTAssertEqual(InchingSetting.switched(held, on: true), InchingSetting(enabled: true, seconds: 2580))
        XCTAssertEqual(InchingSetting.switched(nil, on: true), InchingSetting(enabled: true, seconds: 60))
        XCTAssertEqual(InchingSetting.switched(InchingSetting(enabled: false, seconds: 0), on: true).seconds, 60)
        let twoOutlets = Data([1, 0, 60, 1, 0, 90]).base64EncodedString()
        let changed = try XCTUnwrap(InchingSetting(base64: twoOutlets)).lasting(1500)
        XCTAssertEqual(Data(base64Encoded: changed.base64).map { [UInt8]($0) }, [1, 5, 220, 1, 0, 90])
    }
}
