import BriturnLAN
import Foundation
import TuyaCloud
import XCTest
@testable import NativeBackend

/// The seven briturn* commands over a fake LAN client.
final class BridgeBriturnCommandTests: XCTestCase {
    private func bulb(_ id: String, ip: String, group: String? = nil) -> TuyaJSON {
        var pairs: [(String, TuyaJSON)] = [("id", .string(id)), ("name", .string("Bulb " + id)), ("ip", .string(ip)),
                                           ("category", .string("briturn")), ("version", .string("5"))]
        if let group = group { pairs.append(("group", .string(group))) }
        return .pairs(pairs)
    }

    private func rig(_ devices: [TuyaJSON]? = nil) throws -> BridgeRig {
        let rig = try BridgeRig(self)
        try rig.seedRoster(devices ?? [bulb("b1", ip: "192.0.2.21", group: "Lounge"),
                                       bulb("b2", ip: "192.0.2.22", group: "Lounge"),
                                       Fixture.device(id: "tuya1")])
        return rig
    }

    func testScanUpsertsAndClampsTheWindow() async throws {
        let rig = try rig()
        rig.briturn.found = [BriturnDiscovered(id: "b1", mac: "AABBCCDDEEFF", ip: "192.0.2.99", version: "6"),
                             BriturnDiscovered(id: "b9", mac: "112233445566", ip: "192.0.2.30", version: "5")]
        let reply = try await rig.send(["cmd": "briturnscan", "timeout": 999])
        assertKeys(reply, ["ok", "found", "added", "updated"])
        XCTAssertEqual(reply["found"] as? Int, 2)
        XCTAssertEqual(reply["added"] as? Int, 1)
        XCTAssertEqual(reply["updated"] as? Int, 1)
        XCTAssertEqual(rig.briturn.windows, [rig.config.bridge.briturnScanTimeout.maximum])
        let listed = try await rig.send(["cmd": "list"])
        let devices = try XCTUnwrap(listed["devices"] as? [[String: Any]])
        XCTAssertEqual(devices.first { $0["id"] as? String == "b1" }?["ip"] as? String, "192.0.2.99")
        XCTAssertEqual(devices.first { $0["id"] as? String == "b9" }?["name"] as? String, "Briturn Light 5566")
    }

    func testSetReplyShapeAndErrors() async throws {
        let rig = try rig()
        let reply = try await rig.send(["cmd": "briturnset", "id": "b1", "on": true])
        assertKeys(reply, ["ok", "packets", "status"])
        let status = try XCTUnwrap(reply["status"] as? [String: Any])
        assertKeys(status, ["ok", "on", "raw_power", "mode", "w", "cool", "firmware", "r", "g", "b"])
        XCTAssertEqual(status["raw_power"] as? Int, 0x23)
        let unknown = try await rig.send(["cmd": "briturnset", "id": "tuya1", "on": true])
        XCTAssertEqual(unknown["error"] as? String, "unknown briturn device id")
        let nothing = try await rig.send(["cmd": "briturnset", "id": "b1"])
        XCTAssertEqual(nothing["error"] as? String, "nothing to set: pass 'on', r/g/b, cct and/or brightness")
        let badCct = try await rig.send(["cmd": "briturnset", "id": "b1", "cct": "warm"])
        XCTAssertEqual(badCct["error"] as? String, "cct and brightness must be numbers 0-100")
    }

    func testGroupAssignmentAndGroupSet() async throws {
        let rig = try rig()
        let assigned = try await rig.send(["cmd": "briturngroup", "id": "b1", "group": "  Desk  "])
        assertKeys(assigned, ["ok", "id", "group"])
        XCTAssertEqual(assigned["group"] as? String, "Desk")
        let cleared = try await rig.send(["cmd": "briturngroup", "id": "b1", "group": ""])
        XCTAssertTrue(cleared["group"] is NSNull)
        let wrongType = try await rig.send(["cmd": "briturngroup", "id": "b1", "group": 5])
        XCTAssertEqual(wrongType["error"] as? String, "group must be a string (empty clears)")
        let set = try await rig.send(["cmd": "briturnsetgroup", "group": "Lounge", "on": false])
        assertKeys(set, ["ok", "group", "members", "applied", "results"])
        XCTAssertEqual(set["members"] as? Int, 1, "b1 left the group above; only b2 remains")
        XCTAssertEqual(set["applied"] as? Int, 1)
        XCTAssertEqual((set["results"] as? [String: Any])?["b2"] as? Bool, true)
        let missing = try await rig.send(["cmd": "briturnsetgroup", "on": true])
        XCTAssertEqual(missing["error"] as? String, "group name required")
    }

    func testOneTimerIsChangedByItsHandle() async throws {
        let rig = try rig()
        rig.briturn.timersResult = BriturnTimersResult(timers: [], format: .e0, readonly: false, handles: ["aa", "bb"])
        let read = try await rig.send(["cmd": "briturntimers", "id": "b1"])
        XCTAssertEqual(read["handles"] as? [String], ["aa", "bb"])
        let named: [String: Any] = ["cmd": "briturntimerchange", "id": "b1", "handle": "bb"]
        let changes: [[String: Any]] = [["enable": false], ["remove": true], ["hour": 7, "minute": 5, "days": [0, 6]],
                                        ["hour": 7, "minute": 5, "days": [1], "on": true]]
        for change in changes {
            let done = try await rig.send(named.merging(change) { $1 })
            XCTAssertEqual(done["ok"] as? Bool, true)
            XCTAssertEqual(done["handle"] as? String, "cc")
        }
        rig.briturn.timerFailure = BriturnTimerOutdated()
        let refused = try await rig.send(named.merging(["remove": true]) { $1 })
        XCTAssertEqual(refused["reason"] as? String, "outdated")
        let held = try XCTUnwrap(BriturnTimerRecord(handle: "010f130000fe0ee001002300000000000000000000"))
        rig.briturn.timerFailure = BriturnTimersNotRestored(saved: [held], cause: "silent")
        let lost = try await rig.send(named.merging(["remove": true]) { $1 })
        XCTAssertEqual(lost["reason"] as? String, "lost")
        XCTAssertEqual((lost["timers"] as? [[String: Any]])?.map { $0["time"] as? String }, ["19:00"])
        XCTAssertEqual((lost["timers"] as? [[String: Any]])?.map { $0["paused"] as? Bool }, [true])
        XCTAssertEqual(rig.briturn.timerChanges.map(\.change), [
            .enabled(false), .removed, .edited(hour: 7, minute: 5, weekdays: [0, 6], on: nil),
            .edited(hour: 7, minute: 5, weekdays: [1], on: true)])
        XCTAssertEqual(Set(rig.briturn.timerChanges.map(\.handle)), ["bb"])
        let unknown = try await rig.send(named)
        XCTAssertEqual(unknown["error"] as? String, "unknown timer change")
    }

    func testTimersReadWriteAndGroupWrite() async throws {
        let rig = try rig()
        rig.briturn.timersResult = BriturnTimersResult(
            timers: [BriturnTimerSlot(active: true, paused: false, time: "07:30", days: ["mon", "tue"], action: "on",
                                      r: nil, g: nil, b: nil),
                     BriturnTimerSlot(active: false, paused: nil, time: nil, days: [], action: nil, r: nil, g: nil, b: nil)],
            format: .e0, readonly: false)
        let read = try await rig.send(["cmd": "briturntimers", "id": "b1"])
        assertKeys(read, ["ok", "timers", "format", "readonly"])
        let slots = try XCTUnwrap(read["timers"] as? [[String: Any]])
        assertKeys(slots[0], ["active", "paused", "time", "days", "action", "r", "g", "b"])
        assertKeys(slots[1], ["active", "time", "days", "action"])
        let write = try await rig.send(["cmd": "briturntimerset", "id": "b1", "timers": [["time": "08:00", "action": "on"]]])
        assertKeys(write, ["ok", "timers", "format", "readonly"])
        let bad = try await rig.send(["cmd": "briturntimerset", "id": "b1", "timers": "x"])
        XCTAssertEqual(bad["error"] as? String, "timers must be a list of at most 6 entries")
        let group = try await rig.send(["cmd": "briturntimersetgroup", "group": "Lounge", "timers": []])
        assertKeys(group, ["ok", "group", "members", "applied", "results"])
        XCTAssertEqual(group["members"] as? Int, 2)
        XCTAssertEqual(group["applied"] as? Int, 2)
        let none = try await rig.send(["cmd": "briturntimersetgroup", "group": "Lounge"])
        XCTAssertEqual(none["error"] as? String, "timers list required")
    }
}
