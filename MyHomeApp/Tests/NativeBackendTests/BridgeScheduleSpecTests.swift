import Foundation
import TuyaLocal
import XCTest
@testable import NativeBackend
@testable import TuyaCloud

/// The success shapes of specs, codemap, dplast and the four schedule
/// commands; the sign-in hint on cloud failures; the cap over non-local commands;
/// and the wedged-device cloud-first path.
final class BridgeScheduleSpecTests: XCTestCase {
    private func device(_ id: String = "dev1") -> TuyaJSON {
        .pairs([("id", .string(id)), ("name", .string("Device " + id)), ("ip", .string("192.0.2.10")),
                ("key", .string("0123456789abcdef")), ("version", .string("3.5")),
                ("category", .string("dj")), ("product_id", .string("p1"))])
    }

    private func signedInRig() throws -> BridgeRig {
        let rig = try BridgeRig(self)
        try rig.seedRoster([device()])
        try rig.writeCredentials(BridgeRig.account())
        try rig.writeSession(["email": "user@example.com", "sid": "sid-1", "at": "a", "savedAt": 1])
        return rig
    }

    private func sessionlessRig() throws -> BridgeRig {
        let rig = try BridgeRig(self)
        try rig.seedRoster([device()])
        try rig.writeCredentials(BridgeRig.account())
        return rig
    }

    // MARK: - specs, codemap, dplast

    func testSpecsReplyAndCache() async throws {
        let rig = try signedInRig()
        rig.cloud.specs = ["p1": TuyaProductSpec(
            spec: ["1": TuyaDPSpec(code: "switch_1", type: "Boolean", values: .object(TuyaJSONObject()), access: "rw", name: "Switch")],
            codes: ["switch_1": "1"])]
        let reply = try await rig.send(["cmd": "specs"])
        assertKeys(reply, ["ok", "updated"])
        XCTAssertEqual(reply["updated"] as? Int, 1)
        let codemap = try await rig.send(["cmd": "codemap", "id": "dev1"])
        assertKeys(codemap, ["ok", "updated"])
        let listed = try await rig.send(["cmd": "list"])
        let first = try XCTUnwrap((listed["devices"] as? [[String: Any]])?.first)
        let spec = try XCTUnwrap(first["spec"] as? [String: Any])
        let dp1 = try XCTUnwrap(spec["1"] as? [String: Any])
        XCTAssertEqual(dp1["code"] as? String, "switch_1")
        XCTAssertEqual(dp1["type"] as? String, "Boolean")
        XCTAssertEqual((first["codes"] as? [String: Any])?["switch_1"] as? String, "1")
        let bulk = try await rig.send(["cmd": "specs"])
        XCTAssertEqual(bulk["updated"] as? Int, 0, "a bulk call skips devices that already carry a spec")
    }

    func testSpecsFailureCarriesHint() async throws {
        let rig = try sessionlessRig()
        let reply = try await rig.send(["cmd": "specs", "id": "dev1"])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["error"] as? String, "spec fetch failed")
    }

    func testDPLastSuccessShape() async throws {
        let rig = try signedInRig()
        rig.cloud.dpChange = TuyaDPChange(dpId: "1", value: true, at: 1_700_000_000)
        let reply = try await rig.send(["cmd": "dplast", "id": "dev1"])
        assertKeys(reply, ["ok", "dpId", "value", "at"])
        XCTAssertEqual(reply["dpId"] as? String, "1")
        XCTAssertEqual(reply["value"] as? Bool, true)
        XCTAssertEqual(reply["at"] as? Int, 1_700_000_000)
        let bad = try await rig.send(["cmd": "dplast", "id": "dev1", "dp": "x"])
        XCTAssertEqual(bad["error"] as? String, "bad dp id")
    }

    // MARK: - schedules

    func testSchedulesFlattenedShape() async throws {
        let rig = try signedInRig()
        rig.cloud.timerQueue = [try timerEntries()]
        let reply = try await rig.send(["cmd": "schedules", "id": "dev1"])
        assertKeys(reply, ["ok", "schedules", "source"])
        let item = try XCTUnwrap((reply["schedules"] as? [[String: Any]])?.first)
        assertKeys(item, ["group_id", "category", "alias_name", "loops", "time", "code", "value", "action", "status", "ours"])
        XCTAssertEqual(item["group_id"] as? String, "g1")
        XCTAssertEqual(item["loops"] as? String, "1111100")
        XCTAssertEqual(item["time"] as? String, "07:30")
        XCTAssertEqual(item["action"] as? String, "ON")
        XCTAssertEqual(item["status"] as? Int, 1)
        XCTAssertEqual(item["ours"] as? Bool, true)
    }

    func testSchedAddCreatesOurCategoryTimer() async throws {
        let rig = try signedInRig()
        let reply = try await rig.send(["cmd": "schedadd", "id": "dev1", "name": "Wake", "days": [1, 1, 1, 1, 1, 0, 0],
                                        "time": "07:30", "on": true])
        assertKeys(reply, ["ok", "group_id"])
        XCTAssertEqual(reply["group_id"] as? String, "group-1")
        let body = try XCTUnwrap(rig.cloud.addedBodies.first)
        XCTAssertEqual(body.category, rig.config.bridge.scheduleCategory)
        XCTAssertEqual(body.loops, "1111100")
        XCTAssertEqual(body.instruct.first?.time, "07:30")
        XCTAssertEqual(body.aliasName, "Wake")
    }

    /// A fan light: its schedule and its cloud report are about its fan switch, not the light before it.
    func testFanLightScheduleAndReportUseItsFanSwitch() async throws {
        let rig = try signedInRig()
        func toggle(_ code: String) -> TuyaDPSpec {
            TuyaDPSpec(code: code, type: "Boolean", values: .object(TuyaJSONObject()), access: "rw", name: code)
        }
        rig.cloud.specs = ["p1": TuyaProductSpec(spec: ["20": toggle("switch_led"), "60": toggle("fan_switch")],
                                                 codes: ["switch_led": "20", "fan_switch": "60"])]
        _ = try await rig.send(["cmd": "specs"])
        _ = try await rig.send(["cmd": "schedadd", "id": "dev1", "name": "Wake", "days": [1, 1, 1, 1, 1, 0, 0],
                                "time": "07:30", "on": true])
        let sent = try XCTUnwrap(rig.cloud.addedBodies.first?.instruct.first)
        XCTAssertTrue("\(sent)".contains("fan_switch"), "\(sent)")
        rig.cloud.online = ["dev1": true]
        rig.cloud.reports = ["dev1": TuyaCloudReport(lastReportMilliseconds: 5, power: true)]
        _ = try await rig.send(["cmd": "cloudstatus"])
        XCTAssertEqual(rig.cloud.reportPowerDpIds, ["dev1": "60"])
    }

    func testSchedEditVerifiesByReadBack() async throws {
        let rig = try signedInRig()
        rig.cloud.timerQueue = [try timerEntries(), try timerEntries(time: "08:15")]
        let reply = try await rig.send(["cmd": "schededit", "id": "dev1", "category": "myhomeapp", "group_id": "g1",
                                        "time": "08:15"])
        assertKeys(reply, ["ok"])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(rig.cloud.updatedBodies.first?.instruct.first?.time, "08:15")
    }

    func testSchedEditReportsAnEditThatDidNotTakeEffect() async throws {
        let rig = try signedInRig()
        rig.cloud.timerQueue = [try timerEntries()]
        let reply = try await rig.send(["cmd": "schededit", "id": "dev1", "category": "myhomeapp", "group_id": "g1",
                                        "time": "08:15"])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["error"] as? String, "edit did not take effect")
    }

    func testSchedToggleVerifiesStatusAndReportsFailure() async throws {
        let rig = try signedInRig()
        rig.cloud.timerQueue = [try timerEntries(), try timerEntries(status: 0)]
        let reply = try await rig.send(["cmd": "schedtoggle", "id": "dev1", "category": "myhomeapp", "group_id": "g1",
                                        "enable": false])
        assertKeys(reply, ["ok"])
        XCTAssertEqual(rig.cloud.statusUpdates, [false])
        let stuck = try signedInRig()
        stuck.cloud.timerQueue = [try timerEntries()]
        let failed = try await stuck.send(["cmd": "schedtoggle", "id": "dev1", "category": "myhomeapp", "group_id": "g1",
                                           "enable": false])
        XCTAssertEqual(failed["error"] as? String, "toggle did not take effect")
    }

    func testSchedDeleteReply() async throws {
        let rig = try signedInRig()
        let reply = try await rig.send(["cmd": "scheddel", "id": "dev1", "category": "myhomeapp", "group_id": "g1"])
        assertKeys(reply, ["ok"])
        XCTAssertTrue(rig.cloud.calls.contains("timerRemove"))
        let missing = try await rig.send(["cmd": "scheddel", "id": "dev1", "group_id": "g1"])
        XCTAssertEqual(missing["error"] as? String, "missing category")
    }

    // MARK: - sign-in hint

    func testSessionlessAccountHintsSigninOnEveryCloudFailure() async throws {
        let rig = try sessionlessRig()
        rig.cloud.failing = true
        let status = try await rig.send(["cmd": "cloudstatus"])
        XCTAssertEqual(status["error"] as? String, "cloud status failed")
        XCTAssertEqual(status["appapi"] as? String, "signin_required")
        let sync = try await rig.send(["cmd": "cloudsync"])
        XCTAssertEqual(sync["appapi"] as? String, "signin_required")
        let rescan = try await rig.send(["cmd": "rescan", "window": 1])
        XCTAssertEqual(rescan["appapi"] as? String, "signin_required")
        let empty = try sessionlessRig()
        let emptyStatus = try await empty.send(["cmd": "cloudstatus"])
        XCTAssertEqual(emptyStatus["appapi"] as? String, "signin_required", "the empty-mapping failure carries it too")
        let setReply = try await rig.send(["cmd": "specs", "id": "dev1"])
        XCTAssertEqual(setReply["appapi"] as? String, "signin_required")
    }

    func testSignedInAccountHasNoHint() async throws {
        let rig = try signedInRig()
        rig.cloud.failing = true
        let status = try await rig.send(["cmd": "cloudstatus"])
        XCTAssertNil(status["appapi"])
    }

    // MARK: - cap and wedged devices

    func testGlobalCapAppliesToCloudCommandsToo() async throws {
        let rig = try signedInRig()
        rig.cloud.holdSeconds = 0.05
        rig.cloud.online = ["dev1": true]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<24 { group.addTask { _ = try await rig.send(["cmd": "cloudstatus"]) } }
            try await group.waitForAll()
        }
        XCTAssertLessThanOrEqual(rig.cloud.maxInFlight, 8)
        XCTAssertGreaterThan(rig.cloud.maxInFlight, 1)
    }

    func testWedgedDeviceGoesCloudFirstAfterA914() async throws {
        let rig = try signedInRig()
        rig.wire.script(status: "192.0.2.10", [.failure(TuyaLocalError(code: 914, message: "Check device key or version"))])
        let first = try await rig.send(["cmd": "status", "id": "dev1"])
        XCTAssertEqual(first["via"] as? String, "appapi")
        let wireCalls = rig.wire.callsSnapshot().count
        let second = try await rig.send(["cmd": "status", "id": "dev1"])
        XCTAssertEqual(second["via"] as? String, "appapi")
        XCTAssertEqual(rig.wire.callsSnapshot().count, wireCalls, "the wedged device is not touched")
    }
}
