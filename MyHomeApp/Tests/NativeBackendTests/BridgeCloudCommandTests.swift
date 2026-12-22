import Foundation
import TuyaCloud
import TuyaLocal
import XCTest
@testable import NativeBackend

/// config, setconfig, appapi_signin, cloudsync, rescan, cloudstatus, specs,
/// dplast and the schedule commands.
final class BridgeCloudCommandTests: XCTestCase {
    private func signedInRig(devices: [TuyaJSON] = [Fixture.device(id: "dev1")]) throws -> BridgeRig {
        let rig = try BridgeRig(self)
        try rig.seedRoster(devices)
        try rig.writeCredentials(["appApiEmail": "user@example.com", "apiKey": "key-1234", "apiSecret": "secret-abcdefgh",
                                  "apiRegion": "eu"])
        try rig.writeSession(["email": "user@example.com", "countryCode": "44", "sid": "sid-1", "at": "a", "savedAt": 1])
        return rig
    }

    private func cloudDevice(_ id: String, name: String = "Cloud Name") -> TuyaDevice {
        TuyaDevice(name: name, id: id, key: "k-" + id, mac: "aa:bb:cc:dd:ee:ff", uuid: "u-" + id,
                   category: "dj", productId: "p1", sub: false, icon: "icon")
    }

    // MARK: - config / setconfig

    func testConfigIsMasked() async throws {
        let rig = try signedInRig()
        let reply = try await rig.send(["cmd": "config"])
        assertKeys(reply, ["ok", "config"])
        let config = try XCTUnwrap(reply["config"] as? [String: Any])
        assertKeys(config, ["apiKey", "apiSecretMasked", "apiRegion", "appApiEmail", "appApiCountryCode", "appApiSignedIn",
                            "appApiEmailMasked", "devicesPath", "pollNotes"])
        XCTAssertEqual(config["apiSecretMasked"] as? String, "secr\u{2026}fgh")
        XCTAssertEqual(config["appApiSignedIn"] as? Bool, true)
        XCTAssertEqual(config["appApiEmailMasked"] as? String, "u\u{2026}@example.com")
        XCTAssertEqual(config["appApiCountryCode"] as? String, "44")
        XCTAssertFalse(String(describing: config).contains("secret-abcdefgh"))
    }

    /// A live App API session is the cloud test's answer: saved, with no IoT Core request.
    func testSetConfigWithLiveSessionSavesWithoutTestingIoT() async throws {
        let rig = try signedInRig()
        let app = try await rig.send(["cmd": "setconfig", "appApiEmail": "other@example.com", "appApiCountryCode": "1"])
        assertKeys(app, ["ok", "tested", "source"])
        XCTAssertEqual(app["tested"] as? Bool, true)
        XCTAssertEqual(app["source"] as? String, "appapi")
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: rig.credentialsURL)) as? [String: Any]
        XCTAssertEqual(saved?["appApiEmail"] as? String, "other@example.com")
        XCTAssertEqual(saved?["apiKey"] as? String, "key-1234", "other fields are preserved")
        XCTAssertTrue(rig.iot.calls.isEmpty)
        let bad = try await rig.send(["cmd": "setconfig", "appApiCountryCode": "4x"])
        XCTAssertEqual(bad["error"] as? String, "appApiCountryCode must be digits")
    }

    // MARK: - appapi_signin and session reuse

    func testSignInSendAndVerifyWriteTheSessionFile() async throws {
        let rig = try BridgeRig(self)
        try rig.writeCredentials(["appApiEmail": "user@example.com"])
        let step = try await rig.send(["cmd": "appapi_signin", "step": "send"])
        assertKeys(step, ["ok", "step", "email"])
        XCTAssertEqual(step["step"] as? String, "sent")
        let verify = try await rig.send(["cmd": "appapi_signin", "step": "verify", "code": "123456"])
        assertKeys(verify, ["ok", "step", "devices"])
        XCTAssertEqual(verify["devices"] as? Int, 0)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: rig.sessionURL)) as? [String: Any]
        XCTAssertEqual(saved?["sid"] as? String, "sid-new")
        XCTAssertEqual(saved?["email"] as? String, "user@example.com")
        let permissions = try FileManager.default.attributesOfItem(atPath: rig.sessionURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        let invalid = try await rig.send(["cmd": "appapi_signin", "step": "x"])
        XCTAssertEqual(invalid["error"] as? String, "step must be send or verify")
        let noCode = try await rig.send(["cmd": "appapi_signin", "step": "verify"])
        XCTAssertEqual(noCode["error"] as? String, "code required")
    }

    func testExistingSessionFileIsRestoredWithoutSignIn() async throws {
        let rig = try signedInRig()
        _ = try await rig.send(["cmd": "cloudstatus"])
        XCTAssertEqual(rig.cloud.restored, ["sid-1"])
        XCTAssertFalse(rig.cloud.calls.contains("sendEmailCode"))
    }

    func testSessionOfAnotherEmailIsNotRestored() async throws {
        let rig = try signedInRig()
        try rig.writeSession(["email": "someone@else.org", "sid": "sid-x", "at": "a", "savedAt": 1])
        _ = try await rig.send(["cmd": "cloudstatus"])
        XCTAssertEqual(rig.cloud.restored, [])
        let config = try await rig.send(["cmd": "config"])
        XCTAssertEqual((config["config"] as? [String: Any])?["appApiSignedIn"] as? Bool, false)
    }

    /// No tinytuya.json at all: bridge.py's make_cloud() raises, so the cloud commands fail uniformly.
    func testNoCredentialsIsTheUniformCloudFailure() async throws {
        let rig = try BridgeRig(self)
        try rig.seedRoster([Fixture.device(id: "dev1")])
        let reply = try await rig.send(["cmd": "cloudsync"])
        assertKeys(reply, ["ok", "error", "cloud_capable"])
        XCTAssertEqual(reply["error"] as? String, "cloud request failed: Tuya IoT Core credentials not configured")
        XCTAssertEqual(reply["cloud_capable"] as? Bool, true)
        XCTAssertTrue(rig.iot.calls.isEmpty)
    }

    // MARK: - cloudsync

    func testCloudSyncMergesAndPrunesAfterTwoMisses() async throws {
        let rig = try signedInRig(devices: [Fixture.device(id: "dev1"), Fixture.device(id: "gone", ip: "192.0.2.50")])
        rig.cloud.deviceList = [cloudDevice("dev1"), cloudDevice("new1")]
        rig.cloud.rooms = ["dev1": "Hall"]
        let first = try await rig.send(["cmd": "cloudsync"])
        assertKeys(first, ["ok", "source", "renamed", "added", "pruned", "total", "rooms"])
        XCTAssertEqual(first["source"] as? String, "appapi")
        XCTAssertEqual(first["added"] as? Int, 1)
        XCTAssertEqual(first["renamed"] as? Int, 1)
        XCTAssertEqual(first["pruned"] as? Int, 0)
        XCTAssertEqual(first["total"] as? Int, 3)
        XCTAssertEqual(first["rooms"] as? Int, 1)
        let second = try await rig.send(["cmd": "cloudsync"])
        XCTAssertEqual(second["pruned"] as? Int, 1)
        XCTAssertEqual(second["total"] as? Int, 2)
    }

    private func room(of id: String, _ rig: BridgeRig) async throws -> String? {
        let listed = try await rig.send(["cmd": "list"])
        return (listed["devices"] as? [[String: Any]])?.first { $0["id"] as? String == id }?["room"] as? String
    }

    /// The Kitchen Fan case: added again, it is in no room upstream while this Mac still had the old one.
    func testCloudSyncDropsARoomTheAccountNoLongerHas() async throws {
        // A category the account does not own is never pruned for being missing from its list.
        let light = TuyaJSON.object(TuyaJSONObject([("id", .string("light")), ("category", .string("briturn"))]))
        let rig = try signedInRig(devices: [Fixture.device(id: "dev1"), light])
        rig.cloud.deviceList = [cloudDevice("dev1")]
        _ = try await rig.send(["cmd": "setroom", "id": "dev1", "room": "Hall"])
        _ = try await rig.send(["cmd": "setroom", "id": "light", "room": "Hall"])
        rig.cloud.roomsComplete = false
        _ = try await rig.send(["cmd": "cloudsync"])
        let partial = try await room(of: "dev1", rig)
        XCTAssertEqual(partial, "Hall", "a partial read must not drop a room")
        rig.cloud.roomsComplete = true
        let reply = try await rig.send(["cmd": "cloudsync"])
        XCTAssertEqual(reply["rooms"] as? Int, 1)
        let dropped = try await room(of: "dev1", rig)
        XCTAssertNil(dropped)
        let own = try await room(of: "light", rig)
        XCTAssertEqual(own, "Hall", "a device that is not the account's keeps its own room")
    }

    func testSetRoomMovesATuyaDeviceInTheAccount() async throws {
        let rig = try signedInRig()
        rig.cloud.deviceList = [cloudDevice("dev1")]
        rig.cloud.rooms = ["dev1": "Hall"]
        _ = try await rig.send(["cmd": "cloudsync"])
        let reply = try await rig.send(["cmd": "setroom", "id": "dev1", "room": "Kitchen"])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(rig.cloud.moved, ["dev1": 70])
        let now = try await room(of: "dev1", rig)
        XCTAssertEqual(now, "Kitchen")
    }

    func testSetRoomKeepsTheOldRoomWhenTheAccountDoesNotMoveIt() async throws {
        let rig = try signedInRig()
        rig.cloud.deviceList = [cloudDevice("dev1")]
        rig.cloud.rooms = ["dev1": "Hall"]
        _ = try await rig.send(["cmd": "cloudsync"])
        let unknown = try await rig.send(["cmd": "setroom", "id": "dev1", "room": "Attic"])
        XCTAssertEqual(unknown["error"] as? String, rig.config.texts(.cloudRoomUnknown))
        let cleared = try await rig.send(["cmd": "setroom", "id": "dev1", "room": ""])
        XCTAssertEqual(cleared["error"] as? String, rig.config.texts(.cloudRoomRequired))
        rig.cloud.moveFails = true
        let refused = try await rig.send(["cmd": "setroom", "id": "dev1", "room": "Kitchen"])
        XCTAssertEqual(refused["error"] as? String, rig.config.texts(.cloudRoomFailed))
        XCTAssertTrue(rig.cloud.moved.isEmpty)
        let now = try await room(of: "dev1", rig)
        XCTAssertEqual(now, "Hall")
    }

    func testCloudSyncEmptyListIsAnError() async throws {
        let rig = try signedInRig()
        rig.iot.route("GET", "associated-users/devices", #"{"success": true, "result": {"devices": [], "has_more": false}}"#)
        let reply = try await rig.send(["cmd": "cloudsync"])
        XCTAssertEqual(reply["error"] as? String, "cloud sync failed: empty or unexpected response")
    }

    // MARK: - rescan

    func testRescanMergesLANAndCloud() async throws {
        let rig = try signedInRig(devices: [Fixture.device(id: "dev1", ip: "192.0.2.10")])
        rig.cloud.deviceList = [cloudDevice("dev1"), cloudDevice("new1")]
        rig.scanner.found = [TuyaDiscoveredDevice(id: "dev1", ip: "192.0.2.99", version: "3.4", productKey: nil)]
        let reply = try await rig.send(["cmd": "rescan", "window": 20])
        assertKeys(reply, ["ok", "merged", "cloud", "source", "added"])
        XCTAssertEqual(reply["cloud"] as? Bool, true)
        XCTAssertEqual(reply["added"] as? Int, 1)
        XCTAssertEqual(reply["source"] as? String, "appapi")
        XCTAssertGreaterThanOrEqual(reply["merged"] as? Int ?? 0, 1)
        XCTAssertEqual(rig.scanner.windows, [20])
        let listed = try await rig.send(["cmd": "list"])
        let first = try XCTUnwrap((listed["devices"] as? [[String: Any]])?.first { $0["id"] as? String == "dev1" })
        XCTAssertEqual(first["ip"] as? String, "192.0.2.99")
        XCTAssertEqual(first["version"] as? String, "3.4")
    }

    func testRescanWithoutAccountIsLANOnly() async throws {
        let rig = try BridgeRig(self)
        try rig.seedRoster([Fixture.device(id: "dev1")])
        let reply = try await rig.send(["cmd": "rescan", "window": 1])
        XCTAssertEqual(reply["cloud"] as? Bool, false)
        XCTAssertEqual(reply["source"] as? String, "none")
        XCTAssertEqual(rig.scanner.windows, [rig.config.bridge.rescanWindow.minimum], "window is clamped to the config range")
    }

    func testRescanRefreshesAddressByMAC() async throws {
        let rig = try BridgeRig(self)
        try rig.seedRoster([Fixture.device(id: "dev1", ip: "192.0.2.10", mac: "aa:bb:cc:00:11:22")])
        rig.arp.setTable([ARPEntry(ip: "192.0.2.77", mac: "aa:bb:cc:00:11:22")])
        let reply = try await rig.send(["cmd": "rescan"])
        XCTAssertEqual(reply["merged"] as? Int, 1)
        let listed = try await rig.send(["cmd": "list"])
        XCTAssertEqual((listed["devices"] as? [[String: Any]])?.first?["ip"] as? String, "192.0.2.77")
    }

    // MARK: - cloudstatus, specs, dplast

    func testCloudStatusShape() async throws {
        let rig = try signedInRig()
        rig.cloud.online = ["dev1": true]
        let reply = try await rig.send(["cmd": "cloudstatus"])
        assertKeys(reply, ["ok", "status"])
        XCTAssertEqual((reply["status"] as? [String: Any])?["dev1"] as? Bool, true)
        let unknown = try await rig.send(["cmd": "cloudstatus", "id": "zzz"])
        XCTAssertEqual(unknown["error"] as? String, "unknown device id")
    }

    func testSpecsAndCodemapAnswerForTheDevice() async throws {
        let rig = try signedInRig()
        let specs = try await rig.send(["cmd": "specs", "id": "dev1"])
        XCTAssertNotNil(specs["ok"] as? Bool)
        let codemap = try await rig.send(["cmd": "codemap", "id": "dev1"])
        XCTAssertNotNil(codemap["ok"] as? Bool)
        let unknown = try await rig.send(["cmd": "specs", "id": "zzz"])
        XCTAssertEqual(unknown["error"] as? String, "unknown device id")
    }

    func testDPLastFailureShape() async throws {
        let rig = try signedInRig()
        let reply = try await rig.send(["cmd": "dplast", "id": "dev1", "dp": "1"])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertNotNil(reply["error"] as? String)
    }

    // MARK: - schedules

    func testSchedulesListEmpty() async throws {
        let rig = try signedInRig()
        let reply = try await rig.send(["cmd": "schedules", "id": "dev1"])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual((reply["schedules"] as? [Any])?.count, 0)
        let unknown = try await rig.send(["cmd": "schedules", "id": "zzz"])
        XCTAssertEqual(unknown["error"] as? String, "unknown device id")
    }

    func testScheduleValidation() async throws {
        let rig = try signedInRig()
        let days = try await rig.send(["cmd": "schedadd", "id": "dev1", "time": "07:30", "days": [1, 0], "on": true])
        XCTAssertEqual(days["error"] as? String, "days must be 7 entries (Mon..Sun)")
        let time = try await rig.send(["cmd": "schedadd", "id": "dev1", "time": "7pm", "days": [1, 1, 1, 1, 1, 1, 1], "on": true])
        XCTAssertEqual(time["error"] as? String, "time must be HH:MM")
        let edit = try await rig.send(["cmd": "schededit", "id": "dev1", "group_id": "g1", "on": "maybe"])
        XCTAssertEqual(edit["ok"] as? Bool, false)
        let toggle = try await rig.send(["cmd": "schedtoggle", "id": "dev1", "group_id": "g1", "category": "c", "enable": "x"])
        XCTAssertEqual(toggle["error"] as? String, "enable must be true or false")
    }
}
