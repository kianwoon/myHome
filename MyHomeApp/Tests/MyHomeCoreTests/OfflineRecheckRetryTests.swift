import Foundation
import XCTest
@testable import MyHomeCore

/// A speaker marked offline is re-read up to `offlineRecheckAttempts` times
/// (bounded by `offlineRecheckBudget`) before a command is refused.
@MainActor
final class OfflineRecheckRetryTests: XCTestCase {
    /// A timed-out readBack fetches twice (readKEF retries a timeout once).
    private static let fetchesPerFailedAttempt = 2
    private var store: DeviceStore!
    private var speaker: FakeKEFSpeaker!
    private var device: Device { store.kefSpeakerDevices[0] }

    override func setUp() async throws {
        let defaults = UserDefaults(suiteName: "OfflineRecheckRetryTests-\(UUID())")!
        store = DeviceStore(bridge: NullKEFBridge(), defaults: defaults)
        speaker = FakeKEFSpeaker(state: KEFState(power: .active, volume: 20, muted: false, input: .wifi, maxVolume: 60))
        var config = KEFConfig.defaults
        config.readbackDelay = 0.01
        store.setKEFConfigForTest(config)
        store.setKEFPersistenceForTest(KEFConfigurationStore(defaults: defaults))
        store.setKEFClientFactoryForTest { [speaker] _ in speaker! }
        store.setKEFDiscoverForTest { [] }
        store.addKEFSpeaker(identity: KEFStoreTests.identity, address: "192.0.2.10", name: "Living Room KEF", room: "Living Room")
        await store.refreshKEF(device.id)
        XCTAssertNotEqual(store.reachability(for: device), .offline)
    }

    private func controller(attempts: Int, delay: TimeInterval = 0.01, budget: TimeInterval = 5) -> DeviceController {
        DeviceController(store: store, config: ControlConfig(offlineRecheckAttempts: attempts,
                                                            offlineRecheckDelay: delay,
                                                            offlineRecheckBudget: budget))
    }

    /// Make the speaker offline with one failed read, then reset the read counter baseline.
    private func makeOffline() async -> Int {
        speaker.readFailure = .timeout
        await store.refreshKEF(device.id)
        XCTAssertEqual(store.reachability(for: device), .offline)
        speaker.readFailure = nil
        return speaker.readCount
    }

    func testRecoversOnSecondRead() async {
        let baseline = await makeOffline()
        speaker.failReadsRemaining = Self.fetchesPerFailedAttempt  // first attempt fails, second succeeds
        let result = await controller(attempts: 3).recheckOfflineSpeakers([device])
        XCTAssertEqual(speaker.readCount - baseline, Self.fetchesPerFailedAttempt + 1)
        XCTAssertNotEqual(store.reachability(for: result[0]), .offline)
    }

    func testAlwaysFailingStopsAtConfiguredAttempts() async {
        let baseline = await makeOffline()
        speaker.failReadsRemaining = 100
        let result = await controller(attempts: 3).recheckOfflineSpeakers([device])
        XCTAssertEqual(speaker.readCount - baseline, 3 * Self.fetchesPerFailedAttempt)
        XCTAssertEqual(store.reachability(for: result[0]), .offline)
    }

    func testBudgetStopsFurtherAttempts() async {
        let baseline = await makeOffline()
        speaker.failReadsRemaining = 100
        // The pause (1s) is clipped to the 0.05s budget, so the second attempt finds the deadline passed.
        let result = await controller(attempts: 5, delay: 1, budget: 0.05).recheckOfflineSpeakers([device])
        let reads = speaker.readCount - baseline
        XCTAssertGreaterThanOrEqual(reads, 1)
        XCTAssertLessThan(reads, 5 * Self.fetchesPerFailedAttempt)
        XCTAssertEqual(store.reachability(for: result[0]), .offline)
    }

    func testConfigReadsAttemptsFromDefaults() {
        let defaults = UserDefaults(suiteName: "OfflineRecheckRetryTests-defaults-\(UUID())")!
        XCTAssertEqual(ControlConfig.fromDefaults(defaults).offlineRecheckAttempts, AppSettings.defaultOfflineRecheckAttempts)
        defaults.set(4, forKey: AppSettings.offlineRecheckAttemptsKey)
        XCTAssertEqual(ControlConfig.fromDefaults(defaults).offlineRecheckAttempts, 4)
    }
}
