import Foundation
import XCTest
@testable import NativeBackend
@testable import TuyaCloud

/// status, set, rename, cloudstatus and specs through the cloud fallback order
/// (bridge.py `_remote_call`): IoT Core success, IoT failure then the App API,
/// and both failing. Every Tuya request goes to a scripted transport.
final class BridgeIoTDeviceTests: XCTestCase {
    private let statusReply = IoTReply.ok(#"[{"code": "switch_1", "value": true}, {"code": "bright", "value": 50}]"#)

    // MARK: - status

    func testStatusIoTSuccessIsRekeyedByCodesAndNamesItsPath() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.failLocalStatus()
        rig.iot.route("GET", "dev1/status", statusReply)
        let reply = try await rig.send(["cmd": "status", "id": "dev1"])
        assertKeys(reply, ["ok", "dps", "via"])
        XCTAssertEqual(reply["via"] as? String, "cloud")
        let dps = try XCTUnwrap(reply["dps"] as? [String: Any])
        XCTAssertEqual(dps["1"] as? Bool, true, "switch_1 is dp 1 through the device's codes map")
        XCTAssertEqual(dps["bright"] as? Int, 50, "a code without a mapping keeps its own name")
        XCTAssertTrue(rig.cloud.calls.isEmpty, "the App API is not asked when IoT Core answers")
    }

    func testStatusWithoutAnAddressAsksTheCloud() async throws {
        let fan = Fixture.device(id: "dev1", ip: nil, codes: [("switch_1", "1")])
        let rig = try BridgeRig.iotFirst(self, devices: [fan])
        rig.iot.route("GET", "dev1/status", statusReply)
        let reply = try await rig.send(["cmd": "status", "id": "dev1"])
        XCTAssertEqual(reply["via"] as? String, "cloud")
        XCTAssertEqual((reply["dps"] as? [String: Any])?["1"] as? Bool, true)
    }

    func testStatusIoTFailureFallsBackToAppAPI() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.failLocalStatus()
        rig.iot.route("GET", "dev1/status", IoTReply.failure)
        let reply = try await rig.send(["cmd": "status", "id": "dev1"])
        XCTAssertEqual(reply["via"] as? String, "appapi")
        XCTAssertEqual(rig.iot.calls("GET", "dev1/status").count, 1)
        XCTAssertEqual(rig.cloud.calls, ["deviceStatus"])
    }

    func testStatusBothCloudsFailingKeepsTheLocalErrorAndTheSignInHint() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.failLocalStatus()
        rig.iot.route("GET", "dev1/status", IoTReply.failure)
        rig.cloud.statusDPS = nil
        let reply = try await rig.send(["cmd": "status", "id": "dev1"])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["error"] as? String, "Network Error: Device Unreachable: 905")
        XCTAssertEqual(reply["appapi"] as? String, "signin_required", "the account has no session")
        XCTAssertNil(reply["via"])
    }

    func testStatusWithALiveSessionAsksTheAppAPIFirst() async throws {
        let rig = try BridgeRig.appFirst(self)
        rig.failLocalStatus()
        let reply = try await rig.send(["cmd": "status", "id": "dev1"])
        XCTAssertEqual(reply["via"] as? String, "appapi")
        XCTAssertTrue(rig.iot.calls.isEmpty, "IoT Core is not touched when the App API answers")
    }

    func testStatusAppAPIPrimaryFailingFallsToIoTCoreOnce() async throws {
        let rig = try BridgeRig.appFirst(self)
        rig.failLocalStatus()
        rig.cloud.statusDPS = nil
        rig.iot.route("GET", "dev1/status", statusReply)
        let reply = try await rig.send(["cmd": "status", "id": "dev1"])
        XCTAssertEqual(reply["via"] as? String, "cloud")
        XCTAssertEqual(rig.cloud.calls, ["deviceStatus"])
    }

    func testStatusBothFailingWithAppAPIPrimaryTriesTheAppAPITwiceAndGivesNoHint() async throws {
        let rig = try BridgeRig.appFirst(self)
        rig.failLocalStatus()
        rig.cloud.statusDPS = nil
        rig.iot.route("GET", "dev1/status", IoTReply.failure)
        let reply = try await rig.send(["cmd": "status", "id": "dev1"])
        XCTAssertEqual(reply["error"] as? String, "Network Error: Device Unreachable: 905")
        XCTAssertNil(reply["appapi"])
        XCTAssertEqual(rig.cloud.calls, ["deviceStatus", "deviceStatus"], "primary attempt, then the retry after IoT Core failed")
    }

    func testStatusWithoutIoTCredentialsNeverTriesTheAppAPI() async throws {
        let rig = try BridgeRig(self)
        try rig.seedRoster([BridgeRig.lamp()])
        try rig.writeCredentials(["appApiEmail": "user@example.com"])
        try rig.writeSession(["email": "user@example.com", "sid": "sid-1", "at": "a", "savedAt": 1])
        rig.failLocalStatus()
        let reply = try await rig.send(["cmd": "status", "id": "dev1"])
        XCTAssertEqual(reply["error"] as? String, "Network Error: Device Unreachable: 905")
        XCTAssertTrue(rig.cloud.calls.isEmpty, "bridge.py's make_cloud() raises first, so no cloud path runs")
    }

    // MARK: - set

    func testSetIoTSuccessSendsTheMappedCodes() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.failLocalSet()
        rig.iot.route("POST", "dev1/commands", IoTReply.ok("true"))
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        assertKeys(reply, ["ok", "via", "attempts"])
        XCTAssertEqual(reply["via"] as? String, "cloud")
        let sent = try XCTUnwrap(rig.iot.calls("POST", "dev1/commands").first)
        XCTAssertTrue(sent.body.contains(#""code": "switch_1""#), sent.body)
        XCTAssertTrue(rig.cloud.published.isEmpty)
    }

    func testSetIoTFailureFallsBackToAppAPIPublish() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.failLocalSet()
        rig.iot.route("POST", "dev1/commands", IoTReply.failure)
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        XCTAssertEqual(reply["via"] as? String, "appapi")
        XCTAssertEqual(rig.cloud.published.count, 1)
    }

    func testSetBothFailingKeepsTheLocalError() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.failLocalSet()
        rig.iot.route("POST", "dev1/commands", IoTReply.failure)
        rig.cloud.publishFails = true
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["error"] as? String, "Network Error: Unable to Connect: 901")
        XCTAssertEqual(reply["appapi"] as? String, "signin_required")
    }

    func testSetWithNoCloudCodeSendsNothingAnywhere() async throws {
        let rig = try BridgeRig.iotFirst(self, devices: [Fixture.device(id: "dev1")])
        rig.failLocalSet()
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["error"] as? String, "Network Error: Unable to Connect: 901 (no cloud code for dp 1)")
        XCTAssertTrue(rig.iot.calls.isEmpty)
        XCTAssertTrue(rig.cloud.calls.isEmpty)
    }

    func testSetPartlyMappedSendsWhatItCanAndReportsTheRest() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.failLocalSet()
        rig.iot.route("POST", "dev1/commands", IoTReply.ok("true"))
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true, "9": 3]])
        assertKeys(reply, ["ok", "via", "error", "attempts"])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(reply["error"] as? String, "no cloud code for dp 9")
    }

    // MARK: - rename

    func testRenameIoTSuccessMirrorsTheNameAndSkipsTheAppAPI() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("PUT", "/v1.0/devices/dev1", IoTReply.ok("true"))
        let reply = try await rig.send(["cmd": "rename", "id": "dev1", "name": "Lamp"])
        assertKeys(reply, ["ok", "name"])
        XCTAssertTrue(try XCTUnwrap(rig.iot.calls("PUT").first).body.contains(#""name": "Lamp""#))
        XCTAssertTrue(rig.cloud.renamed.isEmpty)
        let listed = try await rig.send(["cmd": "list"])
        XCTAssertEqual((listed["devices"] as? [[String: Any]])?.first?["name"] as? String, "Lamp")
    }

    func testRenameIoTFailureFallsBackToAppAPI() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("PUT", "/v1.0/devices/dev1", IoTReply.failure)
        let reply = try await rig.send(["cmd": "rename", "id": "dev1", "name": "Lamp"])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(rig.cloud.renamed, ["Lamp"])
    }

    /// A reply that is not JSON is tinytuya's 909 error: a local problem the App API would share, so no retry.
    func testRenameWithANonJSONReplyIsNotRetriedOnTheAppAPI() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("PUT", "/v1.0/devices/dev1", "<html>bad gateway</html>")
        let reply = try await rig.send(["cmd": "rename", "id": "dev1", "name": "Lamp"])
        assertKeys(reply, ["ok", "error"])
        XCTAssertEqual(reply["error"] as? String, "cloud rename failed")
        XCTAssertTrue(rig.cloud.calls.isEmpty)
    }

    func testRenameBothFailingReportsTheRenameFailureAndLeavesTheName() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("PUT", "/v1.0/devices/dev1", IoTReply.failure)
        rig.cloud.renameFails = true
        let reply = try await rig.send(["cmd": "rename", "id": "dev1", "name": "Lamp"])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["error"] as? String, "cloud rename failed")
        XCTAssertEqual(reply["appapi"] as? String, "signin_required")
        let listed = try await rig.send(["cmd": "list"])
        XCTAssertEqual((listed["devices"] as? [[String: Any]])?.first?["name"] as? String, "Device dev1")
    }

    func testRenameWithoutCredentialsIsTheUniformCloudFailure() async throws {
        let rig = try BridgeRig(self)
        try rig.seedRoster([BridgeRig.lamp()])
        let reply = try await rig.send(["cmd": "rename", "id": "dev1", "name": "Lamp"])
        assertKeys(reply, ["ok", "error", "cloud_capable"])
        XCTAssertEqual(reply["cloud_capable"] as? Bool, true)
    }

    // MARK: - cloudstatus

    func testCloudStatusIoTSuccess() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("GET", "/v1.0/devices/dev1", IoTReply.ok(#"{"online": true}"#))
        let reply = try await rig.send(["cmd": "cloudstatus"])
        assertKeys(reply, ["ok", "status"])
        XCTAssertEqual((reply["status"] as? [String: Any])?["dev1"] as? Bool, true)
        XCTAssertTrue(rig.cloud.calls.isEmpty)
    }

    func testCloudStatusIoTFailureFallsBackToAppAPI() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("GET", "/v1.0/devices/dev1", IoTReply.failure)
        rig.cloud.online = ["dev1": false]
        let reply = try await rig.send(["cmd": "cloudstatus"])
        XCTAssertEqual((reply["status"] as? [String: Any])?["dev1"] as? Bool, false)
        XCTAssertEqual(rig.cloud.calls, ["deviceOnline"])
    }

    func testCloudStatusBothFailingAndWithoutCredentials() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("GET", "/v1.0/devices/dev1", IoTReply.failure)
        rig.cloud.failing = true
        let reply = try await rig.send(["cmd": "cloudstatus"])
        XCTAssertEqual(reply["error"] as? String, "cloud status failed")
        XCTAssertEqual(reply["appapi"] as? String, "signin_required")
        XCTAssertNil(reply["unreached"], "both paths refused")
        let bare = try BridgeRig(self)
        try bare.seedRoster([BridgeRig.lamp()])
        let none = try await bare.send(["cmd": "cloudstatus"])
        assertKeys(none, ["ok", "error", "cloud_capable"])
        XCTAssertEqual(none["cloud_capable"] as? Bool, true)
    }

    func testCloudStatusSaysWhenEitherPathGaveNoAnswer() async throws {
        let deadIoT = try BridgeRig.iotFirst(self)
        deadIoT.iot.failWith = URLError(.timedOut)
        deadIoT.cloud.failing = true
        let iotReply = try await deadIoT.send(["cmd": "cloudstatus"])
        XCTAssertEqual(iotReply["unreached"] as? Bool, true)

        let deadApp = try BridgeRig.iotFirst(self)
        deadApp.iot.route("GET", "/v1.0/devices/dev1", IoTReply.failure)
        deadApp.cloud.unreachable = true
        let appReply = try await deadApp.send(["cmd": "cloudstatus"])
        XCTAssertEqual(appReply["ok"] as? Bool, false)
        XCTAssertEqual(appReply["unreached"] as? Bool, true)
    }

    // MARK: - specs

    private let specReply = IoTReply.ok(#"""
    {"functions": [{"code": "switch_1", "dp_id": 1, "type": "Boolean", "values": "{}"}],
     "status": [{"code": "switch_1", "dp_id": 1}, {"code": "battery_percentage", "dp_id": 101}]}
    """#)

    func testSpecsIoTSuccessStoresSpecAndCodes() async throws {
        let rig = try BridgeRig.iotFirst(self, devices: [Fixture.device(id: "dev1")])
        rig.iot.route("GET", "/v1.1/devices/dev1/specifications", specReply)
        let reply = try await rig.send(["cmd": "specs", "id": "dev1"])
        assertKeys(reply, ["ok", "updated"])
        XCTAssertEqual(reply["updated"] as? Int, 1)
        XCTAssertTrue(rig.cloud.calls.isEmpty)
        let listed = try await rig.send(["cmd": "list"])
        let codes = (listed["devices"] as? [[String: Any]])?.first?["codes"] as? [String: Any]
        XCTAssertEqual(codes?["battery_percentage"] as? String, "101")
    }

    func testSpecsIoTFailureFallsBackToAppAPIProductSpecs() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("GET", "/v1.1/devices/dev1/specifications", IoTReply.failure)
        rig.cloud.specs = ["p1": TuyaProductSpec(
            spec: ["1": TuyaDPSpec(code: "switch_1", type: "Boolean", values: .object(TuyaJSONObject()), access: "rw", name: "Switch")],
            codes: ["switch_1": "1"])]
        let reply = try await rig.send(["cmd": "specs", "id": "dev1"])
        XCTAssertEqual(reply["updated"] as? Int, 1)
        XCTAssertEqual(rig.cloud.calls, ["productSpecs"])
    }

    func testSpecsBothFailing() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("GET", "/v1.1/devices/dev1/specifications", IoTReply.failure)
        let reply = try await rig.send(["cmd": "specs", "id": "dev1"])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["error"] as? String, "spec fetch failed")
        XCTAssertEqual(reply["appapi"] as? String, "signin_required")
    }
}
