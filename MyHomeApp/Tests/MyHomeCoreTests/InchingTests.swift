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
}
