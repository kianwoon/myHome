import XCTest
@testable import MyHomeCore

/// Spec-driven controls follow the schema's access mode and scale: a read-only
/// dp (measurement, calibration, internal field) is never a control, and a
/// scaled integer reads in display units. Fixture shapes mirror the roster's
/// stored TuyaDPSpec JSON for a metering plug.
final class CapabilityAccessTests: XCTestCase {
    private let plugSpec = #"""
    {
      "1": {"code": "switch_1", "type": "Boolean", "values": {}, "access": "rw"},
      "17": {"code": "add_ele", "type": "Value", "values": {"min": 0, "max": 50000, "scale": 3, "step": 100, "unit": "kwh"}, "access": "rw"},
      "20": {"code": "cur_voltage", "type": "Value", "values": {"min": 0, "max": 5000, "scale": 1, "step": 1, "unit": "V"}, "access": "ro"},
      "22": {"code": "voltage_coe", "type": "Value", "values": {"min": 0, "max": 1000000000, "scale": 0, "step": 1}, "access": "ro"},
      "38": {"code": "relay_status", "type": "Enum", "values": {"range": ["off", "on", "memory"]}, "access": "rw"},
      "40": {"code": "child_lock", "type": "Boolean", "values": {}, "access": "ro"},
      "50": {"code": "legacy_level", "type": "Value", "values": {"min": 0, "max": 10}}
    }
    """#

    private func capabilities() throws -> [Capability] {
        let spec = try JSONDecoder().decode([String: DPDeclaration].self, from: Data(plugSpec.utf8))
        let device = Device(id: "plug1", name: "Plug", ip: "10.0.0.3", version: "3.4",
                            category: "cz", online: true, spec: spec)
        return device.capabilities
    }

    func testReadOnlyDpsAreNeverControls() throws {
        let state = DeviceState(dps: [:], capabilities: try capabilities())
        XCTAssertEqual(state.controlCapabilities.map(\.dpId), ["17", "38", "50"],
                       "ro value/boolean dps drop out; rw and unstated access stay")
    }

    func testMeasurementsAreDpsThatDeclareAUnit() throws {
        let byId = Dictionary(uniqueKeysWithValues: try capabilities().map { ($0.dpId, $0) })
        XCTAssertEqual(byId["20"]?.isMeasurement, true, "read-only with a unit")
        XCTAssertEqual(byId["17"]?.isMeasurement, false, "a writable number with a unit stays a setting (fan speed, curtain position)")
        XCTAssertEqual(byId["22"]?.isMeasurement, false, "read-only without a unit (calibration)")
        XCTAssertEqual(byId["40"]?.isMeasurement, false, "read-only flag without a unit")
        XCTAssertEqual(byId["50"]?.isMeasurement, false, "a unitless writable number stays a setting")
    }

    func testAccessModeDecodesAndDefaultsToWritable() throws {
        let byId = Dictionary(uniqueKeysWithValues: try capabilities().map { ($0.dpId, $0) })
        XCTAssertEqual(byId["20"]?.access, "ro")
        XCTAssertEqual(byId["20"]?.isWritable, false)
        XCTAssertEqual(byId["17"]?.isWritable, true)
        XCTAssertNil(byId["50"]?.access)
        XCTAssertEqual(byId["50"]?.isWritable, true, "a spec with no stated mode keeps today's behaviour")
    }

    func testScaledValuesReadInDisplayUnits() throws {
        let byId = Dictionary(uniqueKeysWithValues: try capabilities().map { ($0.dpId, $0) })
        let voltage = try XCTUnwrap(byId["20"])
        XCTAssertEqual(voltage.scale, 1)
        XCTAssertEqual(voltage.scaled(2369), 236.9, accuracy: 0.0001)
        XCTAssertEqual(voltage.formatted(.number(2369)), "236.9 V")
        let energy = try XCTUnwrap(byId["17"])
        XCTAssertEqual(energy.scaled(16), 0.016, accuracy: 0.000001)
        XCTAssertEqual(energy.displayNumber(16), "0.016", "keeps every declared decimal")
        let unscaled = try XCTUnwrap(byId["22"])
        XCTAssertEqual(unscaled.displayNumber(559), "559")
    }
}
