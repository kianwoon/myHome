import Foundation
import TuyaBLE
import TuyaCloud
import TuyaLocal
import XCTest
@testable import NativeBackend

/// The reply path of one `set` as "path:result" strings, in the order tried.
func setAttempts(_ reply: [String: Any]) -> [String] {
    (reply[NativeBridge.setAttemptsKey] as? [[String: Any]] ?? []).map {
        "\($0[NativeBridge.attemptPathKey] as? String ?? ""):\($0[NativeBridge.attemptResultKey] as? String ?? "")"
    }
}

/// What the Mac's reach model needs from the bridge: which paths a set tried and whether the device
/// confirmed, when each device was last heard over Bluetooth, the Check again Bluetooth read, and the
/// cloud's last report. Fakes only: no radio, no network.
final class BridgeReachTests: XCTestCase {
    private let uuid = "uuid-device-1"

    private func device(ip: String? = "192.0.2.10") -> TuyaJSON {
        guard case .object(var object) = Fixture.device(id: "dev1", ip: ip, key: "0123456789abcdef", codes: [("switch_1", "1")]) else {
            preconditionFailure("fixture device is an object")
        }
        object["uuid"] = .string(uuid)
        let boolean = TuyaJSON.object(TuyaJSONObject([("code", .string("switch_1")), ("type", .string("Boolean")),
                                                      ("values", .object(TuyaJSONObject()))]))
        object["spec"] = .object(TuyaJSONObject([("1", boolean)]))
        return .object(object)
    }

    private func rig(bluetooth: FakeBluetooth?, signedIn: Bool = false) throws -> BridgeRig {
        let rig = try BridgeRig(self, bluetooth: bluetooth)
        try rig.seedRoster([device()])
        if signedIn {
            try rig.writeCredentials(BridgeRig.account())
            try rig.writeSession(["email": "user@example.com", "sid": "sid-1", "at": "a", "savedAt": 1])
        }
        return rig
    }

    func testBluetoothConfirmedIsTheOnlyAttempt() async throws {
        let ble = FakeBluetooth()
        ble.nearby = [uuid]
        let rig = try rig(bluetooth: ble)
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        XCTAssertEqual(setAttempts(reply), ["bluetooth:confirmed"])
    }

    /// A Bluetooth write whose frames went out but was never confirmed is "not confirmed", and the
    /// other paths still run (the LAN then confirms).
    func testBluetoothNotConfirmedIsReportedThenTheLocalPathRuns() async throws {
        let ble = FakeBluetooth()
        ble.nearby = [uuid]
        ble.failure = .notConfirmed
        let rig = try rig(bluetooth: ble)
        rig.wire.script(set: "192.0.2.10", [.success(["1": .bool(true)])])
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        XCTAssertEqual(setAttempts(reply), ["bluetooth:notConfirmed", "lan:confirmed"])
    }

    /// Nothing reached the device: every path that was tried is listed, Bluetooth first (heard nearby
    /// even though the cloud says the device is offline), none of them confirmed.
    func testNothingReachedListsEveryPathTried() async throws {
        let ble = FakeBluetooth()
        ble.nearby = [uuid]
        ble.failure = .timeout("connect")
        let rig = try rig(bluetooth: ble, signedIn: true)
        rig.cloud.publishFails = true
        rig.wire.script(set: "192.0.2.10", [.failure(TuyaLocalError(code: 901, message: "Network Error: Unable to Connect"))])
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(setAttempts(reply), ["bluetooth:failed", "lan:failed", "cloud:failed"])
        XCTAssertEqual(ble.sets.count, 1, "Bluetooth was tried")
    }

    func testDeviceNotHeardNeverListsBluetooth() async throws {
        let ble = FakeBluetooth()
        let rig = try rig(bluetooth: ble)
        rig.wire.script(set: "192.0.2.10", [.success(["1": .bool(true)])])
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        XCTAssertEqual(setAttempts(reply), ["lan:confirmed"])
    }

    func testNearbyReplyCarriesLastHeardTimesEvenBeyondTheHeardWindow() async throws {
        let ble = FakeBluetooth()
        ble.nearby = []                         // outside the heard window: not in `nearby`
        ble.heardAt = [uuid: Date(timeIntervalSince1970: 1_700_000_000), "uuid-not-in-roster": Date()]
        let rig = try rig(bluetooth: ble)
        let reply = try await rig.send(["cmd": NativeBridge.nearbyCommand])
        XCTAssertEqual(reply[NativeBridge.nearbyReplyKey] as? [String], [])
        let heard = try XCTUnwrap(reply[NativeBridge.nearbyHeardKey] as? [String: Any])
        XCTAssertEqual(Set(heard.keys), ["dev1"], "roster ids only, never a uuid")
        XCTAssertEqual(heard["dev1"] as? Double, 1_700_000_000)
    }

    func testNearbyHeardIsEmptyWhenBluetoothIsOff() async throws {
        let rig = try rig(bluetooth: nil)
        let reply = try await rig.send(["cmd": NativeBridge.nearbyCommand])
        XCTAssertEqual((reply[NativeBridge.nearbyHeardKey] as? [String: Any])?.count, 0)
    }

    func testBluetoothStatusReadsOnlyAHeardDevice() async throws {
        let ble = FakeBluetooth()
        ble.statusPoints = [TuyaBLEDataPoint(id: 1, value: .bool(true))]
        let rig = try rig(bluetooth: ble)
        let quiet = try await rig.send(["cmd": NativeBridge.bluetoothStatusCommand, "id": "dev1"])
        XCTAssertEqual(quiet["ok"] as? Bool, false, "not heard: no Bluetooth read")
        XCTAssertTrue(ble.statusReads.isEmpty)
        ble.nearby = [uuid]
        let reply = try await rig.send(["cmd": NativeBridge.bluetoothStatusCommand, "id": "dev1"])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(reply["via"] as? String, "bluetooth")
        XCTAssertEqual((reply["dps"] as? [String: Any])?["1"] as? Bool, true)
        XCTAssertEqual(ble.statusReads, [uuid])
    }

    func testBluetoothStatusOfADeviceThatReportsNothingIsOkAndEmpty() async throws {
        let ble = FakeBluetooth()
        ble.nearby = [uuid]
        let rig = try rig(bluetooth: ble)
        let reply = try await rig.send(["cmd": NativeBridge.bluetoothStatusCommand, "id": "dev1"])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual((reply["dps"] as? [String: Any])?.count, 0)
    }

    func testBluetoothStatusFailureIsAFailureReply() async throws {
        let ble = FakeBluetooth()
        ble.nearby = [uuid]
        ble.statusFailure = .timeout("status")
        let rig = try rig(bluetooth: ble)
        let reply = try await rig.send(["cmd": NativeBridge.bluetoothStatusCommand, "id": "dev1"])
        XCTAssertEqual(reply["ok"] as? Bool, false)
    }

    /// The cloud's last report (`dpMaxTime`, ms) and kept power ride beside `status`, per device.
    func testCloudStatusCarriesTheLastReportAndKeptPower() async throws {
        let rig = try rig(bluetooth: nil, signedIn: true)
        rig.cloud.online = ["dev1": false]
        rig.cloud.reports = ["dev1": TuyaCloudReport(lastReportMilliseconds: 1_797_163_439_827, power: true)]
        let reply = try await rig.send(["cmd": "cloudstatus"])
        XCTAssertEqual((reply["status"] as? [String: Any])?["dev1"] as? Bool, false)
        let report = try XCTUnwrap((reply[NativeBridge.cloudReportsKey] as? [String: Any])?["dev1"] as? [String: Any])
        XCTAssertEqual(report[NativeBridge.reportLastReportKey] as? Int, 1_797_163_439_827)
        XCTAssertEqual(report[NativeBridge.reportPowerKey] as? Bool, true)
    }

    func testCloudReportParsesDpMaxTimeAndKeptDpsFromAListEntry() {
        let entry = TuyaJSONObject([("devId", .string("dev1")), ("dpMaxTime", .int(1_771_988_371_338)),
                                    ("dps", .object(TuyaJSONObject([("1", .bool(false)), ("2", .int(3))])))])
        XCTAssertEqual(TuyaCloudReport.parse(entry, powerDpId: "1"),
                       TuyaCloudReport(lastReportMilliseconds: 1_771_988_371_338, power: false))
        let text = TuyaJSONObject([("dpMaxTime", .string("5")), ("dps", .string(#"{"1":true}"#))])
        XCTAssertEqual(TuyaCloudReport.parse(text, powerDpId: "1"), TuyaCloudReport(lastReportMilliseconds: 5, power: true))
        XCTAssertNil(TuyaCloudReport.parse(TuyaJSONObject([("devId", .string("dev1"))]), powerDpId: "1"))
    }
}
