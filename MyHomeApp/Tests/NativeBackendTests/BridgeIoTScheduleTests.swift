import Foundation
import XCTest
@testable import NativeBackend
@testable import TuyaCloud

/// The schedule commands through the cloud fallback order (bridge.py
/// `_cloud_reply` :3294): IoT Core's timer routes, the App API behind them.
final class BridgeIoTScheduleTests: XCTestCase {
    private func group(time: String = "07:30", status: Int = 1) -> String {
        #"""
        {"category": "myhomeapp", "groups": [{"group_id": "g1", "timers": [{"time": "\#(time)", "loops": "1111100",
          "status": \#(status), "alias_name": "Wake", "functions": [{"code": "switch_1", "value": true}]}]}]}
        """#
    }

    /// A category-scoped read: one object, in the success envelope.
    private func categoryReply(time: String = "07:30", status: Int = 1) -> String {
        IoTReply.ok(group(time: time, status: status))
    }

    private let timersURL = "/v1.0/devices/dev1/timers"
    /// The harness clock's zone, as the bodies name it.
    private let zoneID = TimeZone(identifier: "UTC")?.identifier ?? ""

    // MARK: - schedules

    func testSchedulesIoTSuccessFlattensTheTimersAndNamesItsPath() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("GET", timersURL, IoTReply.ok("[\(group())]"))
        let reply = try await rig.send(["cmd": "schedules", "id": "dev1"])
        assertKeys(reply, ["ok", "schedules", "source"])
        XCTAssertEqual(reply["source"] as? String, "cloud")
        let item = try XCTUnwrap((reply["schedules"] as? [[String: Any]])?.first)
        XCTAssertEqual(item["group_id"] as? String, "g1")
        XCTAssertEqual(item["time"] as? String, "07:30")
        XCTAssertEqual(item["action"] as? String, "ON")
        XCTAssertEqual(item["ours"] as? Bool, true)
        XCTAssertTrue(rig.cloud.calls.isEmpty)
    }

    func testSchedulesReadsAGroupThatCarriesItsInstructionDirectly() async throws {
        let rig = try BridgeRig.iotFirst(self)
        let flat = #"""
        [{"category": {"category": "other", "status": 1}, "groups": [{"id": "g2", "loops": "1000000", "alias_name": "Flat",
          "status": 0, "instruct": [{"time": "21:00", "functions": [{"code": "switch_1", "value": false}]}]}]}]
        """#
        rig.iot.route("GET", timersURL, IoTReply.ok(flat))
        let reply = try await rig.send(["cmd": "schedules", "id": "dev1"])
        let item = try XCTUnwrap((reply["schedules"] as? [[String: Any]])?.first)
        XCTAssertEqual(item["group_id"] as? String, "g2")
        XCTAssertEqual(item["category"] as? String, "other")
        XCTAssertEqual(item["time"] as? String, "21:00")
        XCTAssertEqual(item["action"] as? String, "OFF")
        XCTAssertEqual(item["status"] as? Int, 0)
    }

    func testSchedulesIoTFailureFallsBackToAppAPI() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("GET", timersURL, IoTReply.failure)
        rig.cloud.timerQueue = [try timerEntries()]
        let reply = try await rig.send(["cmd": "schedules", "id": "dev1"])
        XCTAssertEqual(reply["source"] as? String, "appapi")
        XCTAssertEqual((reply["schedules"] as? [Any])?.count, 1)
        XCTAssertEqual(rig.cloud.calls, ["timerList"])
    }

    func testSchedulesBothFailingGivesTheScheduleErrorAndHint() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("GET", timersURL, IoTReply.failure)
        rig.cloud.timersFail = true
        let reply = try await rig.send(["cmd": "schedules", "id": "dev1"])
        XCTAssertEqual(reply["error"] as? String, "schedule request failed")
        XCTAssertEqual(reply["appapi"] as? String, "signin_required")
        let bare = try BridgeRig(self)
        try bare.seedRoster([BridgeRig.lamp()])
        let none = try await bare.send(["cmd": "schedules", "id": "dev1"])
        assertKeys(none, ["ok", "error", "cloud_capable"])
    }

    // MARK: - schedadd, scheddel

    func testSchedAddPostsTheGroupBodyToIoTCore() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("POST", timersURL, IoTReply.ok(#"{"group_id": "g9"}"#))
        let reply = try await rig.send(["cmd": "schedadd", "id": "dev1", "time": "07:30",
                                        "days": [1, 1, 1, 1, 1, 0, 0], "on": true, "name": "Wake"])
        assertKeys(reply, ["ok", "group_id"])
        XCTAssertEqual(reply["group_id"] as? String, "g9")
        let body = try XCTUnwrap(rig.iot.calls("POST", timersURL).first).body
        for part in [#""category": "myhomeapp""#, #""loops": "1111100""#, #""time_zone": "+00:00""#,
                     "\"timezone_id\": \"\(zoneID)\"", #""alias_name": "Wake""#, #""time": "07:30""#] {
            XCTAssertTrue(body.contains(part), "\(part) in \(body)")
        }
        XCTAssertTrue(rig.cloud.addedBodies.isEmpty)
    }

    func testSchedAddFallsBackToAppAPI() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("POST", timersURL, IoTReply.failure)
        let reply = try await rig.send(["cmd": "schedadd", "id": "dev1", "time": "07:30",
                                        "days": [1, 1, 1, 1, 1, 0, 0], "on": true])
        XCTAssertEqual(reply["group_id"] as? String, "group-1")
        XCTAssertEqual(rig.cloud.addedBodies.count, 1)
    }

    func testSchedDelDeletesThroughIoTCoreThenTheAppAPI() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("DELETE", "/categories/myhomeapp/groups/g1", IoTReply.ok("true"))
        let ok = try await rig.send(["cmd": "scheddel", "id": "dev1", "category": "myhomeapp", "group_id": "g1"])
        XCTAssertEqual(ok["ok"] as? Bool, true)
        XCTAssertEqual(rig.iot.calls("DELETE").count, 1)
        XCTAssertFalse(rig.cloud.calls.contains("timerRemove"))

        let failing = try BridgeRig.iotFirst(self)
        failing.iot.route("DELETE", "/categories/myhomeapp/groups/g1", IoTReply.failure)
        let fallback = try await failing.send(["cmd": "scheddel", "id": "dev1", "category": "myhomeapp", "group_id": "g1"])
        XCTAssertEqual(fallback["ok"] as? Bool, true)
        XCTAssertEqual(failing.cloud.calls, ["timerRemove"])
    }

    // MARK: - schedtoggle, schededit

    func testSchedToggleUsesTheGroupStatusRouteAndReadsBack() async throws {
        let rig = try BridgeRig.iotFirst(self)
        let categoryURL = "\(timersURL)/categories/myhomeapp"
        rig.iot.route("PUT", "/groups/g1/status", IoTReply.ok("true"))
        rig.iot.route("GET", categoryURL, categoryReply(status: 1), categoryReply(status: 0))
        let reply = try await rig.send(["cmd": "schedtoggle", "id": "dev1", "category": "myhomeapp",
                                        "group_id": "g1", "enable": false])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        let put = try XCTUnwrap(rig.iot.calls("PUT").first)
        XCTAssertTrue(put.url.contains("/categories/myhomeapp/groups/g1/status"), put.url)
        XCTAssertTrue(put.body.contains(#""status": 0"#), put.body)
    }

    func testSchedToggleNotAppliedIsReported() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("PUT", "/groups/g1/status", IoTReply.ok("true"))
        rig.iot.route("GET", "\(timersURL)/categories/myhomeapp", categoryReply(status: 1))
        let reply = try await rig.send(["cmd": "schedtoggle", "id": "dev1", "category": "myhomeapp",
                                        "group_id": "g1", "enable": false])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["error"] as? String, "toggle did not take effect")
    }

    func testSchedEditPutsTheGroupWithItsEnabledFlagAndVerifiesTheReadBack() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("PUT", "\(timersURL)/groups/g1", IoTReply.ok("true"))
        rig.iot.route("GET", "\(timersURL)/categories/myhomeapp", categoryReply(time: "07:30"), categoryReply(time: "08:00"))
        let reply = try await rig.send(["cmd": "schededit", "id": "dev1", "category": "myhomeapp",
                                        "group_id": "g1", "time": "08:00"])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        let put = try XCTUnwrap(rig.iot.calls("PUT").first)
        XCTAssertTrue(put.body.contains(#""time": "08:00""#), put.body)
        XCTAssertTrue(put.body.contains(#""status": 1"#), "the timer stays enabled: \(put.body)")
        XCTAssertTrue(put.body.contains("\"timezone_id\": \"\(zoneID)\""), put.body)
    }

    /// With IoT Core unrouted (every call fails), the same commands are answered by the App API.
    func testSchedToggleFallsBackToAppAPIWhenIoTCoreFails() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.cloud.timerQueue = [try timerEntries(status: 1), try timerEntries(status: 0)]
        let reply = try await rig.send(["cmd": "schedtoggle", "id": "dev1", "category": "myhomeapp",
                                        "group_id": "g1", "enable": false])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(rig.cloud.statusUpdates, [false])
        XCTAssertTrue(rig.iot.calls("PUT").count == 1, "IoT Core was tried for the status change first")
    }

    func testSchedEditFallsBackToAppAPIWhenIoTCoreFails() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.cloud.timerQueue = [try timerEntries(time: "07:30"), try timerEntries(time: "08:00")]
        let reply = try await rig.send(["cmd": "schededit", "id": "dev1", "category": "myhomeapp",
                                        "group_id": "g1", "time": "08:00"])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(rig.cloud.updatedBodies.count, 1)
        XCTAssertEqual(rig.iot.calls("PUT").count, 1)
    }

    func testSchedBothPathsFailingForAnEditIsTheScheduleError() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.cloud.timersFail = true
        let reply = try await rig.send(["cmd": "schededit", "id": "dev1", "category": "myhomeapp",
                                        "group_id": "g1", "time": "08:00"])
        XCTAssertEqual(reply["error"] as? String, "schedule request failed")
        XCTAssertEqual(reply["appapi"] as? String, "signin_required")
    }

    func testSchedEditThatDoesNotTakeEffectIsReported() async throws {
        let rig = try BridgeRig.iotFirst(self)
        rig.iot.route("PUT", "\(timersURL)/groups/g1", IoTReply.ok("true"))
        rig.iot.route("GET", "\(timersURL)/categories/myhomeapp", categoryReply(time: "07:30"))
        let reply = try await rig.send(["cmd": "schededit", "id": "dev1", "category": "myhomeapp",
                                        "group_id": "g1", "time": "08:00"])
        XCTAssertEqual(reply["error"] as? String, "edit did not take effect")
    }
}
