import Foundation
import XCTest
@testable import NativeBackend
@testable import TuyaCloud

/// Which paths a `set` starts: the cloud still gets its turn when the device has no LAN address, and
/// no new path starts once the caller's deadline has passed. Fakes only; nothing here touches a device.
final class BridgeSetPathTests: XCTestCase {
    private func attempts(_ reply: [String: Any]) throws -> [[String: String]] {
        let raw = try XCTUnwrap(reply[NativeBridge.setAttemptsKey] as? [[String: Any]])
        return raw.map { [NativeBridge.attemptPathKey: $0[NativeBridge.attemptPathKey] as? String ?? "",
                          NativeBridge.attemptResultKey: $0[NativeBridge.attemptResultKey] as? String ?? ""] }
    }

    func testSetWithNoLANAddressRecordsALANFailureAndStillTriesTheCloud() async throws {
        let device = Fixture.device(id: "dev1", ip: nil, codes: [("switch_1", "1")])
        let rig = try BridgeRig.iotFirst(self, devices: [device])
        rig.iot.route("POST", "dev1/commands", IoTReply.ok("true"))
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(reply["via"] as? String, "cloud")
        XCTAssertEqual(try attempts(reply), [
            [NativeBridge.attemptPathKey: NativeBridge.pathLAN, NativeBridge.attemptResultKey: NativeBridge.resultFailed],
            [NativeBridge.attemptPathKey: NativeBridge.pathCloud, NativeBridge.attemptResultKey: NativeBridge.resultNotConfirmed]])
        XCTAssertEqual(rig.iot.calls("POST", "dev1/commands").count, 1)
        XCTAssertTrue(rig.wire.callsSnapshot().isEmpty, "no LAN address: nothing is sent on the LAN")
    }

    func testSetPastItsDeadlineStartsNoPath() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.wire.script(set: "192.0.2.10", [.success(["1": .bool(true)])])
        rig.iot.route("POST", "dev1/commands", IoTReply.ok("true"))
        let past = Date().addingTimeInterval(-1).timeIntervalSince1970
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true], NativeBridge.setDeadlineKey: past])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertTrue(try attempts(reply).isEmpty, "nothing was started, so nothing is listed")
        XCTAssertTrue(rig.wire.callsSnapshot().isEmpty)
        XCTAssertTrue(rig.iot.calls.isEmpty)
    }

    func testSetStopsBeforeTheCloudWhenTheLANRanPastTheDeadline() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.wire.holdSeconds = 0.3
        rig.failLocalSet()
        rig.iot.route("POST", "dev1/commands", IoTReply.ok("true"))
        let soon = Date().addingTimeInterval(0.1).timeIntervalSince1970
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true], NativeBridge.setDeadlineKey: soon])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(try attempts(reply).map { $0[NativeBridge.attemptPathKey] }, [NativeBridge.pathLAN])
        XCTAssertTrue(rig.iot.calls.isEmpty, "the cloud is not started after the deadline")
    }

    func testSetWithoutADeadlineIsUnchanged() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.failLocalSet()
        rig.iot.route("POST", "dev1/commands", IoTReply.ok("true"))
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        XCTAssertEqual(reply["via"] as? String, "cloud")
    }
}
