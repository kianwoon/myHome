import Combine
import Foundation
import NativeBackend
import XCTest
@testable import MyHomeCore

private final class NearbyBridge: BridgeSending, @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [String]
    private(set) var asked = 0
    init(ids: [String]) { self.ids = ids }
    func set(_ next: [String]) { lock.lock(); ids = next; lock.unlock() }

    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        guard payload["cmd"] as? String == NativeBridge.nearbyCommand else { return ["ok": true] }
        asked += 1
        return ["ok": true, NativeBridge.nearbyReplyKey: ids]
    }
}

/// A Tuya tile follows the iPhone rule: LAN, OR cloud not offline, OR heard over Bluetooth.
@MainActor
final class TuyaReachabilityTests: XCTestCase {
    private let id = "tuya-fan-1"

    private func make(ip: String = "", online: Bool = false, bridge: BridgeSending? = nil) -> (DeviceStore, Device) {
        let store = DeviceStore(bridge: bridge ?? NearbyBridge(ids: []),
                                defaults: UserDefaults(suiteName: "TuyaReach-\(UUID())")!)
        let device = Device(id: id, name: "Master fan", ip: ip, version: "3.4", category: "fs", online: online)
        return (store, device)
    }

    func testCloudOfflineAndNotNearbyIsUnreachable() {
        // The real roster marks every device with an IP online; its status came via the cloud.
        let (store, device) = make(ip: "192.0.2.20", online: true)
        store.applyStatus(id, decoded: [:], viaCloud: true)
        store.cloudOnlineForTest(id, false)
        XCTAssertFalse(store.isTuyaReachable(device))
        XCTAssertFalse(store.isControllable(for: device))
        XCTAssertEqual(store.reachability(for: device), .offline)
    }

    func testCloudOfflineButNearbyIsReachable() {
        let (store, device) = make()
        store.cloudOnlineForTest(id, false)
        store.setTuyaNearbyForTest([id])
        XCTAssertTrue(store.isTuyaReachable(device))
        XCTAssertTrue(store.isControllable(for: device))
        XCTAssertEqual(store.reachability(for: device), .bluetooth)
    }

    func testLANReachableIsReachable() {
        let (store, device) = make(ip: "192.0.2.20", online: true)
        store.applyStatus(id, decoded: [:], viaCloud: false)
        store.cloudOnlineForTest(id, false)
        XCTAssertTrue(store.isTuyaReachable(device))
        XCTAssertEqual(store.reachability(for: device), .wifi)
    }

    func testCloudOnlineIsReachable() {
        let (store, device) = make()
        store.cloudOnlineForTest(id, true)
        XCTAssertTrue(store.isTuyaReachable(device))
        XCTAssertEqual(store.reachability(for: device), .cloud)
    }

    func testRuleAloneCoversTheFourCases() {
        XCTAssertEqual(DeviceStore.tuyaPath(lan: false, cloudOnline: false, nearby: false, hasAddress: true), .offline)
        XCTAssertEqual(DeviceStore.tuyaPath(lan: false, cloudOnline: false, nearby: true, hasAddress: true), .bluetooth)
        XCTAssertEqual(DeviceStore.tuyaPath(lan: true, cloudOnline: false, nearby: false, hasAddress: true), .wifi)
        XCTAssertEqual(DeviceStore.tuyaPath(lan: false, cloudOnline: true, nearby: false, hasAddress: true), .cloud)
    }

    func testUnknownCloudStateOnlyCountsWithAnAddress() {
        XCTAssertEqual(DeviceStore.tuyaPath(lan: false, cloudOnline: nil, nearby: false, hasAddress: true), .cloud)
        XCTAssertEqual(DeviceStore.tuyaPath(lan: false, cloudOnline: nil, nearby: false, hasAddress: false), .offline)
    }

    func testPollRefreshReadsNearbyAndPublishesOnlyOnChange() async {
        let bridge = NearbyBridge(ids: [id])
        let (store, _) = make(bridge: bridge)
        var published = 0
        let watch = store.$tuyaNearby.dropFirst().sink { _ in published += 1 }
        await store.refreshTuyaNearby()
        await store.refreshTuyaNearby()
        XCTAssertEqual(store.tuyaNearby, [id])
        XCTAssertEqual(published, 1, "an unchanged set is not republished")
        bridge.set([])
        await store.refreshTuyaNearby()
        XCTAssertTrue(store.tuyaNearby.isEmpty)
        XCTAssertEqual(published, 2)
        watch.cancel()
    }
}
