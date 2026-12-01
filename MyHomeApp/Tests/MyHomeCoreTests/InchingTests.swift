import Foundation
import XCTest
@testable import MyHomeCore

final class InchingTests: XCTestCase {
    func testDecodesDeviceValue() throws {
        let setting = try XCTUnwrap(InchingSetting(base64: "AQoU"))
        XCTAssertTrue(setting.enabled)
        XCTAssertEqual(setting.seconds, 2580)
    }

    func testEncodeRoundTrip() throws {
        XCTAssertEqual(InchingSetting(enabled: true, seconds: 2580).base64, "AQoU")
        let off = InchingSetting(enabled: false, seconds: 600)
        XCTAssertEqual(InchingSetting(base64: off.base64), off)
        XCTAssertFalse(try XCTUnwrap(InchingSetting(base64: off.base64)).enabled)
    }

    func testTrailingChannelBytesArePreserved() throws {
        let raw = Data([1, 0x0A, 0x14, 0, 0x00, 0x3C]).base64EncodedString()
        var setting = try XCTUnwrap(InchingSetting(base64: raw))
        setting.seconds = 300
        setting.enabled = false
        let encoded = try XCTUnwrap(Data(base64Encoded: setting.base64))
        XCTAssertEqual([UInt8](encoded), [0, 0x01, 0x2C, 0, 0x00, 0x3C])
    }

    func testBadInputIsNil() {
        XCTAssertNil(InchingSetting(base64: "!!!not base64"))
        XCTAssertNil(InchingSetting(base64: ""))
        XCTAssertNil(InchingSetting(base64: Data([1, 2]).base64EncodedString()))
    }

    func testSecondsAreClamped() throws {
        let high = InchingSetting(enabled: true, seconds: 1_000_000)
        XCTAssertEqual(try XCTUnwrap(InchingSetting(base64: high.base64)).seconds, 65535)
        let low = InchingSetting(enabled: true, seconds: -5)
        XCTAssertEqual(try XCTUnwrap(InchingSetting(base64: low.base64)).seconds, 0)
    }

    func testInchingIsInteractiveButOtherStringDpsAreNot() {
        let spec = ControlFixtures.spec(#"""
        {"1": {"code": "switch_1", "type": "Boolean", "values": {}},
         "9": {"code": "countdown_1", "type": "Integer", "values": {"min": 0, "max": 86400, "step": 1}},
         "43": {"code": "Switch_Inching", "type": "String", "values": {}},
         "44": {"code": "cycle_time", "type": "String", "values": {}}}
        """#)
        let plug = ControlFixtures.device("plug1", name: "Rice Cooker", category: "cz", spec: spec)
        let state = DeviceState(dps: ["43": .string("AQoU")], capabilities: plug.capabilities)
        let codes = state.controlCapabilities.map(\.code)
        XCTAssertTrue(codes.contains("Switch_Inching"))
        XCTAssertFalse(codes.contains("cycle_time"))
        let inching = plug.capabilities.first { $0.dpId == "43" }
        XCTAssertEqual(inching?.isInching, true)
        XCTAssertEqual(inching?.isInteractive, true)
        XCTAssertEqual(plug.capabilities.first { $0.dpId == "44" }?.isInteractive, false)
    }

    // MARK: time left

    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let on = InchingSetting(enabled: true, seconds: 2580)

    func testSecondsLeft() {
        let started = now.addingTimeInterval(-300)
        XCTAssertEqual(on.secondsLeft(poweredOnAt: started, now: now, isOn: true), 2280)
        XCTAssertEqual(on.secondsLeft(poweredOnAt: now.addingTimeInterval(-9999), now: now, isOn: true), 0)
        XCTAssertNil(on.secondsLeft(poweredOnAt: started, now: now, isOn: false))
        XCTAssertNil(InchingSetting(enabled: false, seconds: 2580).secondsLeft(poweredOnAt: started, now: now, isOn: true))
        XCTAssertNil(on.secondsLeft(poweredOnAt: nil, now: now, isOn: true))
    }

    func testDurationLabel() {
        XCTAssertEqual(InchingSetting.durationLabel(2580), "43 min")
        XCTAssertEqual(InchingSetting.durationLabel(3900), "1h 5m")
        XCTAssertEqual(InchingSetting.durationLabel(3600), "1h")
        XCTAssertEqual(InchingSetting.durationLabel(45), "45 s")
    }

    func testDetailText() {
        let started = now.addingTimeInterval(-300)
        XCTAssertEqual(on.detailText(poweredOnAt: started, now: now, isOn: true), "On · 43 min · 38 min left")
        XCTAssertEqual(on.detailText(poweredOnAt: nil, now: now, isOn: true), "On · 43 min")
        XCTAssertEqual(on.detailText(poweredOnAt: started, now: now, isOn: false), "On · 43 min")
        XCTAssertEqual(InchingSetting(enabled: false, seconds: 2580).detailText(poweredOnAt: started, now: now, isOn: true), "Off · 43 min")
    }

    func testTimeLeftText() {
        let started = now.addingTimeInterval(-300)
        XCTAssertEqual(on.timeLeftText(poweredOnAt: started, now: now, isOn: true), "Turns off in 38 min")
        XCTAssertEqual(on.timeLeftText(poweredOnAt: nil, now: now, isOn: true), "Turns off within 43 min")
        XCTAssertNil(on.timeLeftText(poweredOnAt: started, now: now, isOn: false))
        XCTAssertNil(InchingSetting(enabled: false, seconds: 60).timeLeftText(poweredOnAt: started, now: now, isOn: true))
    }

    func testPowerOnTracker() {
        var tracker = PowerOnTracker()
        tracker.observe("a", isOn: true, now: now)
        XCTAssertNil(tracker.poweredOnAt["a"], "unknown -> on must not record")
        tracker.observe("a", isOn: false, now: now)
        tracker.observe("a", isOn: true, now: now)
        XCTAssertEqual(tracker.poweredOnAt["a"], now)
        tracker.observe("a", isOn: true, now: now.addingTimeInterval(60))
        XCTAssertEqual(tracker.poweredOnAt["a"], now, "on -> on keeps the original time")
        tracker.observe("a", isOn: false, now: now.addingTimeInterval(90))
        XCTAssertNil(tracker.poweredOnAt["a"])
    }

    func testSeedAppliesWhenOnWithNoTime() {
        var tracker = PowerOnTracker()
        let seeded = now.addingTimeInterval(-600)
        tracker.observe("a", isOn: true, now: now)
        tracker.seed("a", at: seeded)
        XCTAssertEqual(tracker.poweredOnAt["a"], seeded)
    }

    func testSeedNeverOverridesObservedTime() {
        var tracker = PowerOnTracker()
        tracker.observe("a", isOn: false, now: now)
        tracker.observe("a", isOn: true, now: now)
        tracker.seed("a", at: now.addingTimeInterval(-600))
        XCTAssertEqual(tracker.poweredOnAt["a"], now)
    }

    func testSeedIgnoredWhenOffOrUnknown() {
        var tracker = PowerOnTracker()
        tracker.seed("unknown", at: now)
        XCTAssertNil(tracker.poweredOnAt["unknown"])
        tracker.observe("a", isOn: false, now: now)
        tracker.seed("a", at: now)
        XCTAssertNil(tracker.poweredOnAt["a"])
    }

    func testGoingOffClearsSeededTime() {
        var tracker = PowerOnTracker()
        tracker.observe("a", isOn: true, now: now)
        tracker.seed("a", at: now.addingTimeInterval(-60))
        tracker.observe("a", isOn: false, now: now.addingTimeInterval(10))
        XCTAssertNil(tracker.poweredOnAt["a"])
    }

    func testLookupThrottle() {
        var tracker = PowerOnTracker()
        XCTAssertTrue(tracker.claimLookup("a", now: now, minInterval: 300))
        XCTAssertFalse(tracker.claimLookup("a", now: now.addingTimeInterval(299), minInterval: 300))
        XCTAssertTrue(tracker.claimLookup("b", now: now, minInterval: 300))
        XCTAssertTrue(tracker.claimLookup("a", now: now.addingTimeInterval(300), minInterval: 300))
    }
}
