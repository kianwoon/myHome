import Foundation
import TuyaCloud
import TuyaLocal
import XCTest
@testable import NativeBackend

/// ping, list, status, set, rename, setroom, the cap and the unknown command:
/// each reply's keys and types as the Swift callers read them.
final class BridgeCoreCommandTests: XCTestCase {
    private func rig(devices: [TuyaJSON] = [Fixture.device(id: "dev1")], signedIn: Bool = false) throws -> BridgeRig {
        let rig = try BridgeRig(self)
        try rig.seedRoster(devices)
        if signedIn {
            try rig.writeCredentials(BridgeRig.account())
            try rig.writeSession(["email": "user@example.com", "sid": "sid-1", "at": "a", "savedAt": 1])
        }
        return rig
    }

    func testPlistSectionDecodesAndTextsAreComplete() throws {
        let section = try BridgeConfigFixture.section()
        XCTAssertNil(section["enabled"], "there is no switch: the native backend is the only backend")
        let config = try BridgeConfigFixture.load()
        XCTAssertEqual(config.texts.missingKeys, [])
        XCTAssertEqual(config.backend.exchange.maxConcurrentExchanges, 8)
        XCTAssertEqual(config.backend.local.errorTexts.count, 15)
    }

    func testPingAndUnknownCommand() async throws {
        let rig = try rig()
        let ping = try await rig.send(["cmd": "ping"])
        assertKeys(ping, ["ok"])
        XCTAssertEqual(ping["ok"] as? Bool, true)
        let unknown = try await rig.send(["cmd": "nope"])
        assertKeys(unknown, ["ok", "error"])
        XCTAssertEqual(unknown["ok"] as? Bool, false)
        XCTAssertEqual(unknown["error"] as? String, "unknown command")
        let missing = try await rig.send([:])
        XCTAssertEqual(missing["error"] as? String, "unknown command")
    }

    func testListShape() async throws {
        let rig = try rig()
        let reply = try await rig.send(["cmd": "list"])
        assertKeys(reply, ["ok", "devices"])
        let devices = try XCTUnwrap(reply["devices"] as? [[String: Any]])
        XCTAssertEqual(devices.count, 1)
        assertKeys(devices[0], ["id", "name", "ip", "version", "category", "group", "room", "online", "spec", "codes"])
        XCTAssertEqual(devices[0]["id"] as? String, "dev1")
        XCTAssertEqual(devices[0]["ip"] as? String, "192.0.2.10")
        XCTAssertEqual(devices[0]["online"] as? Bool, true)
        XCTAssertTrue(devices[0]["room"] is NSNull)
    }

    func testStatusLocalOK() async throws {
        let rig = try rig()
        rig.wire.script(status: "192.0.2.10", [.success(["1": .bool(true), "2": .int(50)])])
        let reply = try await rig.send(["cmd": "status", "id": "dev1"])
        assertKeys(reply, ["ok", "dps"])
        let dps = try XCTUnwrap(reply["dps"] as? [String: Any])
        XCTAssertEqual(dps["1"] as? Bool, true)
        XCTAssertEqual(dps["2"] as? Int, 50)
        XCTAssertTrue(rig.cloud.calls.isEmpty)
    }

    func testStatusFallsBackToAppAPIWithVia() async throws {
        let rig = try rig(signedIn: true)
        rig.wire.script(status: "192.0.2.10", [.failure(TuyaLocalError(code: 905, message: "Network Error: Device Unreachable"))])
        let reply = try await rig.send(["cmd": "status", "id": "dev1"])
        assertKeys(reply, ["ok", "dps", "via"])
        XCTAssertEqual(reply["via"] as? String, "appapi")
        XCTAssertEqual(reply["ok"] as? Bool, true)
    }

    func testStatusTotalFailureKeepsOriginalLocalError() async throws {
        let rig = try rig(signedIn: true)
        rig.cloud.statusDPS = nil
        rig.wire.script(status: "192.0.2.10", [.failure(TuyaLocalError(code: 905, message: "Network Error: Device Unreachable"))])
        let reply = try await rig.send(["cmd": "status", "id": "dev1"])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["error"] as? String, "Network Error: Device Unreachable: 905")
        XCTAssertNil(reply["via"])
    }

    func testStatusErrorsForUnknownAndAddresslessDevices() async throws {
        let rig = try rig(devices: [Fixture.device(id: "dev1", ip: nil)])
        let unknown = try await rig.send(["cmd": "status", "id": "zzz"])
        XCTAssertEqual(unknown["error"] as? String, "unknown device id")
        let noIP = try await rig.send(["cmd": "status", "id": "dev1"])
        XCTAssertEqual(noIP["error"] as? String, "device has no known ip")
        let noId = try await rig.send(["cmd": "status"])
        XCTAssertEqual(noId["error"] as? String, "missing device id")
    }

    func testSetLocalConfirmed() async throws {
        let rig = try rig()
        rig.wire.script(set: "192.0.2.10", [.success(["1": .bool(false)])])
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": false]])
        assertKeys(reply, ["ok", "dps", "confirmed", "attempts"])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual((reply["dps"] as? [String: Any])?["1"] as? Bool, false)
        XCTAssertEqual(reply["confirmed"] as? Bool, true)
        XCTAssertNil(reply["via"])
        XCTAssertTrue(rig.cloud.published.isEmpty)
        XCTAssertEqual(setAttempts(reply), ["lan:confirmed"], "the reply says which path was tried and that the device confirmed")
    }

    func testSetFallsBackToAppAPI() async throws {
        let rig = try rig(devices: [Fixture.device(id: "dev1", codes: [("switch_1", "1")])], signedIn: true)
        rig.wire.script(set: "192.0.2.10", [.failure(TuyaLocalError(code: 901, message: "Network Error: Unable to Connect"))])
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        assertKeys(reply, ["ok", "via", "attempts"])
        XCTAssertEqual(reply["via"] as? String, "appapi")
        XCTAssertEqual(rig.cloud.published.count, 1)
        XCTAssertEqual(setAttempts(reply), ["lan:failed", "cloud:notConfirmed"], "a cloud publish that was accepted is not the device's confirmation")
    }

    func testSetTotalFailureKeepsOriginalLocalError() async throws {
        let rig = try rig(devices: [Fixture.device(id: "dev1", codes: [("switch_1", "1")])], signedIn: true)
        rig.cloud.publishFails = true
        rig.wire.script(set: "192.0.2.10", [.failure(TuyaLocalError(code: 901, message: "Network Error: Unable to Connect"))])
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["error"] as? String, "Network Error: Unable to Connect: 901")
        XCTAssertEqual(setAttempts(reply), ["lan:failed", "cloud:failed"], "nothing reached the device: both paths are listed as tried")
    }

    func testSetRejectsEmptyDPS() async throws {
        let rig = try rig()
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": [String: Any]()])
        XCTAssertEqual(reply["error"] as? String, "dps must be a non-empty object")
    }

    func testSetRoomAndRename() async throws {
        let rig = try rig(signedIn: true)
        let room = try await rig.send(["cmd": "setroom", "id": "dev1", "room": "Kitchen"])
        assertKeys(room, ["ok", "id", "room"])
        XCTAssertEqual(room["room"] as? String, "Kitchen")
        let tooLong = try await rig.send(["cmd": "setroom", "id": "dev1", "room": String(repeating: "x", count: 41)])
        XCTAssertEqual(tooLong["error"] as? String, "room must be 1-40 characters")
        let rename = try await rig.send(["cmd": "rename", "id": "dev1", "name": "Desk"])
        assertKeys(rename, ["ok", "name"])
        XCTAssertEqual(rename["name"] as? String, "Desk")
        let listed = try await rig.send(["cmd": "list"])
        let first = try XCTUnwrap((listed["devices"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["room"] as? String, "Kitchen")
        XCTAssertEqual(first["name"] as? String, "Desk")
        let badName = try await rig.send(["cmd": "rename", "id": "dev1", "name": ""])
        XCTAssertEqual(badName["error"] as? String, "name must be 1-50 characters")
    }

    func testGlobalCapOfEightOverAllCommands() async throws {
        let devices = (0..<20).map { Fixture.device(id: "dev\($0)", ip: "192.0.2.\(10 + $0)") }
        let rig = try rig(devices: devices)
        rig.wire.holdSeconds = 0.05
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask { _ = try await rig.send(["cmd": "status", "id": "dev\(index)"]) }
            }
            try await group.waitForAll()
        }
        XCTAssertLessThanOrEqual(rig.wire.maxTotal, 8)
        XCTAssertGreaterThan(rig.wire.maxTotal, 1)
    }
}
