import Foundation
import XCTest
@testable import MyHomeCore

/// A cloud status read that got no answer is due again at the next cycle, once; a refusal is not.
@MainActor
final class CloudStatusRetryTests: XCTestCase {
    private final class StatusBridge: BridgeSending, @unchecked Sendable {
        var reply: [String: Any] = ["ok": false, "unreached": true]
        var timesOut = false
        func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
            if timesOut { throw BridgeError.timeout }
            return reply
        }
    }

    private let bridge = StatusBridge()
    private lazy var store = DeviceStore(bridge: bridge, defaults: UserDefaults(suiteName: "CloudStatusRetryTests-\(UUID())")!)

    func testNoAnswerIsDueAgainOnce() async {
        await store.refreshCloudStatus()
        XCTAssertTrue(store.isCloudStatusDue)
        await store.refreshCloudStatus()
        XCTAssertFalse(store.isCloudStatusDue)
    }

    func testABridgeTimeoutCountsAsNoAnswer() async {
        bridge.timesOut = true
        await store.refreshCloudStatus()
        XCTAssertTrue(store.isCloudStatusDue)
    }

    func testARefusalWaitsForTheInterval() async {
        bridge.reply = ["ok": false, "cloud_capable": false]
        await store.refreshCloudStatus()
        XCTAssertFalse(store.isCloudStatusDue)
        XCTAssertTrue(store.cloudEnvBroken)
    }

    func testASuccessfulRetryIsApplied() async {
        await store.refreshCloudStatus()
        bridge.reply = ["ok": true, "status": ["dev1": true]]
        await store.refreshCloudStatus()
        XCTAssertFalse(store.isCloudStatusDue)
        XCTAssertEqual(store.cloudOnline["dev1"], true)
    }
}
