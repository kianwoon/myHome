import Foundation
import XCTest
@testable import NativeBackend
@testable import TuyaCloud

/// cloudsync and rescan: which cloud roster is used, in which order, and what
/// each reply names as its `source` (bridge.py handle_cloudsync :2151,
/// handle_rescan :777).
final class BridgeIoTRosterTests: XCTestCase {
    private let rosterReply = IoTReply.ok(#"""
    {"devices": [
      {"id": "dev1", "name": "Cloud Lamp", "local_key": "k1", "category": "dj", "product_id": "p1", "model": "M1",
       "product_name": "Lamp", "uuid": "u1", "icon": "x/y.png"},
      {"id": "new1", "name": "New Plug", "local_key": "k2", "category": "cz", "product_id": "p2"}],
     "has_more": false}
    """#)
    private let factoryReply = IoTReply.ok(#"[{"id": "dev1", "mac": "aabbccddeeff", "uuid": "u1", "sn": "s1"}]"#)

    private func routeRoster(_ rig: BridgeRig) {
        rig.iot.route("GET", "associated-users/devices", rosterReply)
        rig.iot.route("GET", "factory-infos", factoryReply)
    }

    private func appDevice(_ id: String) -> TuyaDevice {
        TuyaDevice(name: "App Name", id: id, key: "k", mac: "aa:bb:cc:dd:ee:ff", uuid: "u", category: "dj",
                   productId: "p1", sub: false, icon: "i")
    }

    // MARK: - cloudsync

    func testCloudSyncAppRosterIsPrimaryAndIoTCoreIsUntouched() async throws {
        let rig = try BridgeRig.appFirst(self)
        rig.cloud.deviceList = [appDevice("dev1")]
        let reply = try await rig.send(["cmd": "cloudsync"])
        XCTAssertEqual(reply["source"] as? String, "appapi")
        XCTAssertTrue(rig.iot.calls.isEmpty)
    }

    func testCloudSyncFallsToIoTCoreWhenTheAppRosterIsEmptyAndFillsRooms() async throws {
        // No session: the room map is IoT Core's too (with a session the App API would place rooms first).
        let rig = try BridgeRig.iotFirst(self)
        routeRoster(rig)
        rig.iot.route("GET", "/v1.0/homes/1/rooms/7/devices", IoTReply.ok(#"[{"id": "dev1"}]"#))
        rig.iot.route("GET", "/v1.0/homes/1/rooms", IoTReply.ok(#"{"rooms": [{"room_id": 7, "name": "Hall"}]}"#))
        rig.iot.route("GET", "/v1.0/users/u-1/homes", IoTReply.ok(#"[{"home_id": 1}]"#))
        rig.iot.route("GET", "/v1.0/devices/dev1", IoTReply.ok(#"{"uid": "u-1"}"#))
        let reply = try await rig.send(["cmd": "cloudsync"])
        assertKeys(reply, ["ok", "source", "renamed", "added", "pruned", "total", "rooms"])
        XCTAssertEqual(reply["source"] as? String, "cloud")
        XCTAssertEqual(reply["added"] as? Int, 1)
        XCTAssertEqual(reply["rooms"] as? Int, 1)
        XCTAssertEqual(rig.cloud.calls.first, "devices", "the App API was asked for its roster before IoT Core")
        let listed = try await rig.send(["cmd": "list"])
        let first = try XCTUnwrap((listed["devices"] as? [[String: Any]])?.first { $0["id"] as? String == "dev1" })
        XCTAssertEqual(first["name"] as? String, "Cloud Lamp")
        XCTAssertEqual(first["room"] as? String, "Hall")
        let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: rig.rosterURL)) as? [[String: Any]]
        let record = try XCTUnwrap(stored?.first { $0["id"] as? String == "dev1" })
        XCTAssertEqual(record["model"] as? String, "M1", "IoT Core fields the App API roster lacks are merged")
        XCTAssertEqual(record["key"] as? String, "k1")
    }

    func testCloudSyncIoTOnlyAccountAndItsFailureText() async throws {
        let rig = try BridgeRig.iotOnly(self)
        routeRoster(rig)
        let ok = try await rig.send(["cmd": "cloudsync"])
        XCTAssertEqual(ok["source"] as? String, "cloud")
        XCTAssertEqual(ok["total"] as? Int, 2)

        let failing = try BridgeRig.iotOnly(self)
        failing.iot.route("GET", "associated-users/devices", IoTReply.failure)
        let reply = try await failing.send(["cmd": "cloudsync"])
        assertKeys(reply, ["ok", "error", "cloud_capable"])
        XCTAssertEqual(reply["error"] as? String, "cloud request failed: Code 28841004: quota exceeded")
    }

    func testCloudSyncRefusedKeyIsReportedNotRetried() async throws {
        let rig = try BridgeRig.iotOnly(self)
        rig.iot.tokenText = #"{"success": false, "msg": "clientId is invalid", "code": 1004}"#
        let reply = try await rig.send(["cmd": "cloudsync"])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertTrue((reply["error"] as? String ?? "").hasPrefix("cloud request failed: "))
        XCTAssertTrue(rig.cloud.calls.isEmpty)
    }

    func testCloudSyncSaysWhenTheCloudGaveNoAnswer() async throws {
        let deadIoT = try BridgeRig.iotOnly(self)
        deadIoT.iot.failWith = URLError(.timedOut)
        let iotReply = try await deadIoT.send(["cmd": "cloudsync"])
        XCTAssertEqual(iotReply["unreached"] as? Bool, true)

        // The App API timed out and IoT Core then refused: still worth another try.
        let deadApp = try BridgeRig.appFirst(self)
        deadApp.cloud.unreachable = true
        deadApp.iot.route("GET", "associated-users/devices", IoTReply.failure)
        let appReply = try await deadApp.send(["cmd": "cloudsync"])
        XCTAssertEqual(appReply["ok"] as? Bool, false)
        XCTAssertEqual(appReply["unreached"] as? Bool, true)

        let refused = try BridgeRig.appFirst(self)
        refused.cloud.failing = true
        refused.iot.route("GET", "associated-users/devices", IoTReply.failure)
        let refusal = try await refused.send(["cmd": "cloudsync"])
        XCTAssertEqual(refusal["ok"] as? Bool, false)
        XCTAssertNil(refusal["unreached"])
    }

    // MARK: - rescan

    func testRescanAppRosterIsPrimary() async throws {
        let rig = try BridgeRig.appFirst(self)
        rig.cloud.deviceList = [appDevice("dev1")]
        let reply = try await rig.send(["cmd": "rescan", "window": 15])
        XCTAssertEqual(reply["source"] as? String, "appapi")
        XCTAssertTrue(rig.iot.calls.isEmpty)
    }

    func testRescanFallsToIoTCoreWhenAnAccountWithASessionHasNoAppRoster() async throws {
        let rig = try BridgeRig.appFirst(self)
        routeRoster(rig)
        let reply = try await rig.send(["cmd": "rescan", "window": 15])
        assertKeys(reply, ["ok", "merged", "cloud", "source", "added"])
        XCTAssertEqual(reply["cloud"] as? Bool, true)
        XCTAssertEqual(reply["source"] as? String, "cloud")
        XCTAssertEqual(reply["added"] as? Int, 1)
    }

    func testRescanSessionlessAccountDoesNotAskIoTCoreAndFlagsSignIn() async throws {
        let rig = try BridgeRig.iotFirst(self)
        routeRoster(rig)
        let reply = try await rig.send(["cmd": "rescan", "window": 15])
        XCTAssertEqual(reply["cloud"] as? Bool, false)
        XCTAssertEqual(reply["source"] as? String, "none")
        XCTAssertEqual(reply["appapi"] as? String, "signin_required")
        XCTAssertTrue(rig.iot.calls.isEmpty)
    }

    func testRescanWithoutAnAccountAsksIoTCoreAndDegradesToLANOnlyOnFailure() async throws {
        let rig = try BridgeRig.iotOnly(self)
        routeRoster(rig)
        let ok = try await rig.send(["cmd": "rescan", "window": 15])
        XCTAssertEqual(ok["source"] as? String, "cloud")
        XCTAssertEqual(ok["added"] as? Int, 1)

        let failing = try BridgeRig.iotOnly(self)
        failing.iot.route("GET", "associated-users/devices", IoTReply.failure)
        let reply = try await failing.send(["cmd": "rescan", "window": 15])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(reply["cloud"] as? Bool, false)
        XCTAssertEqual(reply["source"] as? String, "none")
    }
}
