import XCTest
@testable import MyHomeCore

/// Cover open/closed and battery are read by code and the dp's own range, with the inversion rule,
/// the same way the iPhone/iPad read them. Fixture: the roster's curtain spec shape.
final class DeviceReadingsTests: XCTestCase {
    private let curtainSpec = #"""
    {
      "1": {"code": "control", "type": "Enum", "values": {"range": ["open", "stop", "close"]}, "access": "rw"},
      "2": {"code": "percent_control", "type": "Value", "values": {"min": 0, "max": 100, "unit": "%"}, "access": "rw"},
      "3": {"code": "percent_state", "type": "Value", "values": {"min": 0, "max": 100, "unit": "%"}, "access": "ro"},
      "13": {"code": "battery_percentage", "type": "Value", "values": {"min": 0, "max": 100, "unit": "%"}, "access": "ro"}
    }
    """#

    private func rules(inverted: Bool) -> DeviceReadingRules {
        DeviceReadingRules(positionCodes: ["percent_state", "percent_control"], positionInverted: inverted,
                           closedAtPercent: 0, batteryCodes: ["battery_percentage"], batteryLowPercent: 20)
    }

    private func state(_ dps: [String: DPSValue]) throws -> DeviceState {
        let spec = try JSONDecoder().decode([String: DPDeclaration].self, from: Data(curtainSpec.utf8))
        let device = Device(id: "cl1", name: "Curtain", ip: "10.0.0.4", version: "3.4",
                            category: "cl", online: true, spec: spec)
        return DeviceState(dps: dps, capabilities: device.capabilities)
    }

    func testInvertedZeroReadsFullyOpen() throws {
        let s = try state(["1": .string("open"), "2": .number(100), "3": .number(0)])
        XCTAssertEqual(s.openPercent(rules(inverted: true)), 100)
        XCTAssertEqual(s.isOpen(rules(inverted: true)), true)
    }

    func testInvertedHundredReadsClosed() throws {
        let s = try state(["3": .number(100)])
        XCTAssertEqual(s.isOpen(rules(inverted: true)), false)
    }

    func testReportedPositionWinsOverTarget() throws {
        let s = try state(["2": .number(0), "3": .number(60)])
        XCTAssertEqual(s.openPercent(rules(inverted: false)), 60)
    }

    func testBatteryByCode() throws {
        let s = try state(["13": .number(80)])
        XCTAssertEqual(s.batteryLevel(rules(inverted: true)), 80)
        XCTAssertNil(try state([:]).batteryLevel(rules(inverted: true)))
    }

    func testRulesParseFromHomeDictionary() throws {
        let plist: [String: Any] = ["home": ["positionCodes": ["percent_state"], "positionInverted": true,
                                             "closedAtPercent": 0, "batteryCodes": ["battery_percentage"],
                                             "batteryLowPercent": 20]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let parsed = try XCTUnwrap(DeviceReadingRules(plist: data))
        XCTAssertTrue(parsed.positionInverted)
        XCTAssertEqual(parsed.batteryLowPercent, 20)
        XCTAssertNil(DeviceReadingRules(dictionary: [:]))
    }
}
