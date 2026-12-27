import Foundation
import XCTest
@testable import MyHomeCore

/// A cloud sync that got no answer is due again at the next cycle, and the error is shown only
/// when that one fails too. A refusal is shown at once.
@MainActor
final class CloudSyncRetryTests: XCTestCase {
    private final class SyncBridge: BridgeSending, @unchecked Sendable {
        var failing = true
        var unreached = true
        func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
            if payload["cmd"] as? String == "cloudsync", failing {
                return ["ok": false, "error": "cloud down", "unreached": unreached]
            }
            return ["ok": true, "devices": [[String: Any]]()]
        }
    }

    private let bridge = SyncBridge()
    private lazy var store = DeviceStore(bridge: bridge, defaults: UserDefaults(suiteName: "CloudSyncRetryTests-\(UUID())")!)

    func testFirstFailureIsQuietAndDueAgain() async {
        await store.cloudSync()
        XCTAssertNil(store.errorText)
        XCTAssertTrue(store.isCloudSyncDue)
    }

    func testSecondFailureIsShownAndWaitsForTheInterval() async {
        await store.cloudSync()
        await store.cloudSync()
        XCTAssertEqual(store.errorText, "cloud down")
        XCTAssertFalse(store.isCloudSyncDue)
    }

    func testARefusalIsShownAtOnceAndNotRetried() async {
        bridge.unreached = false
        await store.cloudSync()
        XCTAssertEqual(store.errorText, "cloud down")
        XCTAssertFalse(store.isCloudSyncDue)
    }

    func testASuccessfulRetryEndsIt() async {
        await store.cloudSync()
        bridge.failing = false
        await store.cloudSync()
        XCTAssertFalse(store.isCloudSyncDue)
        XCTAssertNil(store.cloudReach.lastMiss)
    }
}
