import Foundation
import HomeReach
import NativeBackend
import XCTest
@testable import MyHomeCore

/// A bridge that answers `set` from a script, can time out, and can hold the first `set` until released.
/// No network, no radio.
private final class WriteBridge: BridgeSending, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [[String: Any]] = []
    private var held: CheckedContinuation<Void, Never>?
    var holdFirstSet = false
    var timesOut = false
    var reply: [String: Any] = ["ok": true]

    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        lock.lock()
        requests.append(payload)
        let isSet = payload["cmd"] as? String == "set"
        let hold = isSet && holdFirstSet
        if hold { holdFirstSet = false }
        let answer = reply, out = timesOut && isSet
        lock.unlock()
        if hold { await withCheckedContinuation { cont in lock.lock(); held = cont; lock.unlock() } }
        if out { throw BridgeError.timeout }
        return answer
    }

    func release() { lock.lock(); let cont = held; held = nil; lock.unlock(); cont?.resume() }
    var sets: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return requests.filter { $0["cmd"] as? String == "set" } }
}

private func attemptsReply(_ attempts: [(String, String)], ok: Bool) -> [String: Any] {
    ["ok": ok, NativeBridge.setAttemptsKey: attempts.map { [NativeBridge.attemptPathKey: $0.0, NativeBridge.attemptResultKey: $0.1] }]
}

/// Writes that are not taps (a scene, voice) tell the reach record what they found; a tap that gets no
/// answer in time is "sent, not confirmed"; two writes to one device never overlap (design R3, R4a).
@MainActor
final class TuyaReachWriteTests: XCTestCase {
    private let heater = Device(id: "heater", name: "Heater", ip: "192.0.2.11", version: "3.4", category: "kg", online: true)
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    private func make(_ bridge: WriteBridge) throws -> DeviceStore {
        let settings = try ReachSettings(nearbyHoldSeconds: 300, bluetoothValueFreshSeconds: 600, quietAfterDays: 30,
                                         tapBudgetSeconds: 20, lanFreshSeconds: 600)
        let config = ReachConfig(settings: settings, confirmReadDelaySeconds: 0.01, confirmReadAttempts: 2)
        let store = DeviceStore(bridge: bridge, defaults: UserDefaults(suiteName: "TuyaReachWrite-\(UUID())")!, reachConfig: config)
        store.setRosterForTest([heater])
        store.tuyaReach.now = { [unowned self] in self.clock }
        return store
    }

    // MARK: - Finding 1: a non-tap write leaves no stale live value

    func testSceneOnSentButNotConfirmedOverBluetoothMakesPowerUnknown() async throws {
        let bridge = WriteBridge()
        bridge.reply = attemptsReply([("bluetooth", "notConfirmed")], ok: false)
        let store = try make(bridge)
        store.cloudOnlineForTest("heater", true)
        store.noteTuyaRead("heater", power: false, via: .lan)
        XCTAssertEqual(store.tuyaPower(heater), .live(false, via: .lan))
        clock = clock.addingTimeInterval(1)
        _ = await store.setDpsReporting(heater, ["1": true])
        XCTAssertEqual(store.tuyaPower(heater), .unknown, "the device may have changed: the older read is not live")
        XCTAssertNil(store.reachFacts(for: heater).lastProbeFailedAt, "a sent write is not a failed probe")
    }

    /// The common scene path: the LAN failed and the cloud accepted (an ok reply). The cloud's word is only
    /// "accepted", so the value stays unknown even though the reply echoes it.
    func testSceneAcceptedByTheCloudOnlyLeavesThePowerUnknown() async throws {
        let bridge = WriteBridge()
        var reply = attemptsReply([("lan", "failed"), ("cloud", "notConfirmed")], ok: true)
        reply["via"] = "cloud"
        reply["dps"] = ["1": true]
        bridge.reply = reply
        let store = try make(bridge)
        store.cloudOnlineForTest("heater", true)
        store.noteTuyaRead("heater", power: false, via: .lan)
        clock = clock.addingTimeInterval(1)
        let result = await store.setDpsReporting(heater, ["1": true])
        guard case .applied = result else { return XCTFail("\(result)") }
        XCTAssertFalse(store.tuyaPower(heater).isLive, "\(store.tuyaPower(heater))")
        XCTAssertFalse(store.homeIsOn(heater))
    }

    func testSceneWriteThatReachedNothingNotesAFailedProbe() async throws {
        let bridge = WriteBridge()
        bridge.reply = attemptsReply([("lan", "failed"), ("cloud", "failed")], ok: false)
        let store = try make(bridge)
        _ = await store.setDpsReporting(heater, ["1": true])
        XCTAssertNotNil(store.reachFacts(for: heater).lastProbeFailedAt)
    }

    func testSceneWriteConfirmedOverLANIsARead() async throws {
        let bridge = WriteBridge()
        var reply = attemptsReply([("lan", "confirmed")], ok: true)
        reply["dps"] = ["1": true]
        bridge.reply = reply
        let store = try make(bridge)
        _ = await store.setDpsReporting(heater, ["1": true])
        XCTAssertEqual(store.tuyaPower(heater), .live(true, via: .lan))
    }

    // MARK: - Finding 2: the tap timeout does not lie, and writes do not overlap

    func testTapWithNoAnswerInTimeIsSentNotConfirmedAndNotAFailedProbe() async throws {
        let bridge = WriteBridge()
        bridge.timesOut = true
        let store = try make(bridge)
        store.noteTuyaRead("heater", power: false, via: .lan)
        clock = clock.addingTimeInterval(1)
        let outcome = await store.tuyaTap(heater, on: true)
        guard case .sentNotConfirmed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertNil(store.reachFacts(for: heater).lastProbeFailedAt, "the write may have landed: nothing is held against the device")
        XCTAssertEqual(store.tuyaTapResultText(heater)?.key, .tapResultSentNotConfirmed)
        XCTAssertEqual(store.tuyaPower(heater), .unknown)
        XCTAssertFalse(store.isTrying(heater))
        let deadline = try XCTUnwrap(bridge.sets.first?[NativeBridge.setDeadlineKey] as? Double, "the bridge is told when to stop starting paths")
        XCTAssertEqual(deadline, Date().timeIntervalSince1970 + 20, accuracy: 5)
    }

    func testASecondTapAndANonTapWriteWaitForTheTapInFlight() async throws {
        let bridge = WriteBridge()
        bridge.holdFirstSet = true
        bridge.reply = attemptsReply([("lan", "confirmed")], ok: true)
        let store = try make(bridge)
        let first = Task { await store.tuyaTap(heater, on: true) }
        while !store.isTrying(heater) { await Task.yield() }
        while bridge.sets.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }

        _ = await store.tuyaTap(heater, on: false)   // a second tap while one is in flight sends nothing
        XCTAssertEqual(bridge.sets.count, 1)

        let scene = Task { await store.setDpsReporting(heater, ["1": false]) }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(bridge.sets.count, 1, "a scene write queues behind the tap")

        bridge.release()
        _ = await first.value
        _ = await scene.value
        XCTAssertEqual(bridge.sets.count, 2, "the queued write goes out once the tap is over")
    }
}
