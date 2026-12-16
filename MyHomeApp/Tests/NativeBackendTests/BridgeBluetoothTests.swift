import Foundation
import TuyaBLE
import TuyaCloud
import TuyaLocal
import XCTest
@testable import NativeBackend

/// A scripted Bluetooth router: which uuids are nearby, what `set` does, and what it was asked.
final class FakeBluetooth: TuyaBluetoothRouting, @unchecked Sendable {
    private let lock = NSLock()
    var nearby: Set<String> = []
    var failure: TuyaBLEError?
    private(set) var started = 0
    private(set) var stopped = 0
    private(set) var sets: [(uuid: String, dps: [TuyaBLEDataPoint])] = []
    private(set) var secKeys: [String?] = []

    func start() async { lock.lock(); started += 1; lock.unlock() }
    func stop() async { lock.lock(); stopped += 1; lock.unlock() }
    func isNearby(uuid: String) async -> Bool { lock.lock(); defer { lock.unlock() }; return nearby.contains(uuid) }
    func nearbyUUIDs() async -> Set<String> { lock.lock(); defer { lock.unlock() }; return nearby }
    /// Protocol per uuid; a uuid not listed was never heard.
    var protocols: [String: UInt8] = [:]
    func advertisedProtocol(uuid: String) async -> UInt8? { lock.lock(); defer { lock.unlock() }; return protocols[uuid] }

    func set(credentials: TuyaBLECredentials, dps: [TuyaBLEDataPoint]) async throws -> [TuyaBLEDataPoint] {
        lock.lock(); sets.append((credentials.uuid, dps)); secKeys.append(credentials.secKey); let failing = failure; lock.unlock()
        if let failing { throw failing }
        return dps
    }

    /// When each uuid's last advert was heard (a uuid not listed was never heard).
    var heardAt: [String: Date] = [:]
    func lastHeard(uuid: String) async -> Date? { lock.lock(); defer { lock.unlock() }; return heardAt[uuid] }

    /// What `status` reports, or the error it throws; the uuids it was asked about.
    var statusPoints: [TuyaBLEDataPoint] = []
    var statusFailure: TuyaBLEError?
    private(set) var statusReads: [String] = []
    func status(credentials: TuyaBLECredentials) async throws -> [TuyaBLEDataPoint] {
        lock.lock(); statusReads.append(credentials.uuid); let failing = statusFailure; let points = statusPoints; lock.unlock()
        if let failing { throw failing }
        return points
    }
}

/// `set` tries Bluetooth first when the device is nearby, and otherwise runs the unchanged
/// local -> cloud order.
final class BridgeBluetoothTests: XCTestCase {
    private let uuid = "uuid-device-1"

    private func device(ip: String? = "192.0.2.10", key: String? = "0123456789abcdef", spec: Bool = true,
                        withUUID: Bool = true) -> TuyaJSON {
        guard case .object(var object) = Fixture.device(id: "dev1", ip: ip, key: key, codes: [("switch_1", "1")]) else {
            preconditionFailure("fixture device is an object")
        }
        if withUUID { object["uuid"] = .string(uuid) }
        if spec {
            func entry(_ type: String, _ values: TuyaJSON = .object(TuyaJSONObject())) -> TuyaJSON {
                .object(TuyaJSONObject([("code", .string("c")), ("type", .string(type)), ("values", values)]))
            }
            let range = TuyaJSON.object(TuyaJSONObject([("range", .array([.string("low"), .string("high")]))]))
            object["spec"] = .object(TuyaJSONObject([("1", entry("Boolean")), ("2", entry("Enum", range)),
                                                     ("3", entry("Raw"))]))
        }
        return .object(object)
    }

    private func rig(_ device: TuyaJSON, bluetooth: FakeBluetooth?) throws -> BridgeRig {
        let rig = try BridgeRig(self, bluetooth: bluetooth)
        try rig.seedRoster([device])
        return rig
    }

    func testNearbyDeviceIsWrittenOverBluetoothAndNothingElseIsTouched() async throws {
        let ble = FakeBluetooth()
        ble.nearby = [uuid]
        let rig = try rig(device(), bluetooth: ble)
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true, "2": "high"]])
        assertKeys(reply, ["ok", "dps", "confirmed", "via", "attempts"])
        XCTAssertEqual(reply["via"] as? String, "bluetooth")
        XCTAssertEqual(reply["confirmed"] as? Bool, true)
        XCTAssertEqual((reply["dps"] as? [String: Any])?["2"] as? String, "high", "echoes what was sent")
        XCTAssertEqual(ble.sets.count, 1)
        XCTAssertEqual(Set(ble.sets[0].dps.map(\.id)), [1, 2])
        XCTAssertEqual(ble.sets[0].dps.first { $0.id == 2 }?.value, .enum(1), "enum goes out as its index")
        XCTAssertTrue(rig.wire.callsSnapshot().isEmpty, "no LAN exchange")
        XCTAssertTrue(rig.cloud.published.isEmpty)
    }

    func testNearbyCommandListsRosterIdsHeardOverBluetooth() async throws {
        let ble = FakeBluetooth()
        ble.nearby = [uuid, "uuid-not-in-roster"]
        let rig = try rig(device(), bluetooth: ble)
        let reply = try await rig.send(["cmd": NativeBridge.nearbyCommand])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(reply[NativeBridge.nearbyReplyKey] as? [String], ["dev1"], "ids only, never a uuid or key")
        ble.nearby = []
        let quiet = try await rig.send(["cmd": NativeBridge.nearbyCommand])
        XCTAssertEqual(quiet[NativeBridge.nearbyReplyKey] as? [String], [])
    }

    func testNearbyCommandIsEmptyWhenBluetoothIsOff() async throws {
        let rig = try rig(device(), bluetooth: nil)
        let reply = try await rig.send([ "cmd": NativeBridge.nearbyCommand])
        XCTAssertEqual(reply[NativeBridge.nearbyReplyKey] as? [String], [])
    }

    func testProtocol4DeviceGetsTheCloudSecKeyFetchedOnceAndCached() async throws {
        let ble = FakeBluetooth()
        ble.nearby = [uuid]
        ble.protocols = [uuid: 4]
        let rig = try rig(device(), bluetooth: ble)
        rig.cloud.secKey = "fake-seckey-0123"
        try rig.writeCredentials(BridgeRig.account())
        for _ in 0..<2 {
            let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
            XCTAssertEqual(reply["via"] as? String, "bluetooth")
        }
        XCTAssertEqual(ble.secKeys, ["fake-seckey-0123", "fake-seckey-0123"])
        XCTAssertEqual(rig.cloud.calls.filter { $0 == "deviceSecKey" }.count, 1, "fetched once")
    }

    func testProtocol3DeviceNeverAsksForASecKey() async throws {
        let ble = FakeBluetooth()
        ble.nearby = [uuid]
        ble.protocols = [uuid: 3]
        let rig = try rig(device(), bluetooth: ble)
        rig.cloud.secKey = "fake-seckey-0123"
        try rig.writeCredentials(BridgeRig.account())
        _ = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        XCTAssertEqual(ble.secKeys, [nil])
        XCTAssertFalse(rig.cloud.calls.contains("deviceSecKey"))
    }

    func testProtocol4WithAWrongLengthOrMissingKeyGoesWithoutOne() async throws {
        for key in [nil, "short"] as [String?] {
            let ble = FakeBluetooth()
            ble.nearby = [uuid]
            ble.protocols = [uuid: 4]
            let rig = try rig(device(), bluetooth: ble)
            rig.cloud.secKey = key
            try rig.writeCredentials(BridgeRig.account())
            for _ in 0..<2 { _ = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]]) }
            XCTAssertEqual(ble.secKeys, [nil, nil], "\(String(describing: key))")
            XCTAssertEqual(rig.cloud.calls.filter { $0 == "deviceSecKey" }.count, 1, "an unusable answer is not re-asked")
        }
    }

    func testBluetoothNeedsNoLANAddress() async throws {
        let ble = FakeBluetooth()
        ble.nearby = [uuid]
        let rig = try rig(device(ip: nil), bluetooth: ble)
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": false]])
        XCTAssertEqual(reply["via"] as? String, "bluetooth")
    }

    func testNotNearbyKeepsTheLocalPath() async throws {
        let ble = FakeBluetooth()
        let rig = try rig(device(), bluetooth: ble)
        rig.wire.script(set: "192.0.2.10", [.success(["1": .bool(true)])])
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        assertKeys(reply, ["ok", "dps", "confirmed", "attempts"])
        XCTAssertNil(reply["via"])
        XCTAssertTrue(ble.sets.isEmpty)
    }

    func testBluetoothFailureFallsBackToTheLocalPath() async throws {
        let ble = FakeBluetooth()
        ble.nearby = [uuid]
        ble.failure = .timeout("device report")
        let rig = try rig(device(), bluetooth: ble)
        rig.wire.script(set: "192.0.2.10", [.success(["1": .bool(true)])])
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertNil(reply["via"], "served locally after the Bluetooth miss")
        XCTAssertEqual(ble.sets.count, 1)
    }

    func testUntypeableOrKeylessDevicesNeverTryBluetooth() async throws {
        let cases: [(String, TuyaJSON, [String: Any])] = [
            ("raw dp", device(), ["3": "00"]),
            ("dp missing from the spec", device(), ["9": true]),
            ("no spec at all", device(spec: false), ["1": true]),
            ("no uuid", device(withUUID: false), ["1": true]),
            ("no key", device(key: nil), ["1": true]),
            ("enum label outside the range", device(), ["2": "turbo"])
        ]
        for (name, entry, dps) in cases {
            let ble = FakeBluetooth()
            ble.nearby = [uuid]
            let rig = try rig(entry, bluetooth: ble)
            rig.wire.script(set: "192.0.2.10", [.success(nil)])
            _ = try await rig.send(["cmd": "set", "id": "dev1", "dps": dps])
            XCTAssertTrue(ble.sets.isEmpty, name)
        }
    }

    func testNoBluetoothSectionLeavesRepliesUnchanged() async throws {
        let rig = try rig(device(), bluetooth: nil)
        rig.wire.script(set: "192.0.2.10", [.success(["1": .bool(true)])])
        let reply = try await rig.send(["cmd": "set", "id": "dev1", "dps": ["1": true]])
        assertKeys(reply, ["ok", "dps", "confirmed", "attempts"])
    }

    func testBridgeStartsScanningAndStopReleasesIt() async throws {
        let ble = FakeBluetooth()
        let rig = try rig(device(), bluetooth: ble)
        for _ in 0..<100 where ble.started == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(ble.started, 1)
        rig.bridge.stop()
        for _ in 0..<100 where ble.stopped == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(ble.stopped, 1)
    }

    func testShippedConfigCarriesTheBluetoothSection() throws {
        let config = try BridgeConfigFixture.load()
        let ble = try XCTUnwrap(config.backend.tuyaBLE)
        XCTAssertNoThrow(try ble.validate())
        // The Mac gives a tap `reach.tapBudgetSeconds`; one Bluetooth attempt must leave room in it for the LAN and cloud fallback.
        let budget = try XCTUnwrap(BridgeConfigFixture.section()["reach"] as? [String: Any])["tapBudgetSeconds"] as? Double
        XCTAssertLessThan(ble.attemptTimeoutSeconds, try XCTUnwrap(budget))
        XCTAssertNotNil(ble.statusWindowSeconds, "Bluetooth status reads (Check again) need a status window")
    }
}
