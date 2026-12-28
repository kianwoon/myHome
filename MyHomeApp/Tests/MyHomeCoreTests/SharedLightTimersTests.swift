import XCTest
@testable import MyHomeCore

/// Lights that hold their own timers, as the backend reads and replaces them.
private final class LightsBridge: BridgeSending, @unchecked Sendable {
    private let lock = NSLock()
    private var held: [String: [[String: Any]]]
    private var silent: Set<String> = []
    private var written: [String] = []

    init(_ held: [String: [[String: Any]]]) { self.held = held }

    func silence(_ ids: Set<String>) { lock.withLock { silent = ids } }
    var writes: [String] { lock.withLock { written } }
    func times(_ id: String) -> [String] { lock.withLock { held[id, default: []].compactMap { $0["time"] as? String } } }

    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        lock.withLock {
            guard let id = payload["id"] as? String, !silent.contains(id) else { return ["ok": false, "error": "silent"] }
            if payload["cmd"] as? String == "briturntimerset", let timers = payload["timers"] as? [[String: Any]] {
                guard payload["handles"] as? [String] == handles(id) else { return ["ok": false, "error": "changed"] }
                written.append(id)
                held[id] = timers.map { $0.merging(["active": true]) { $1 } }
            }
            return ["ok": true, "timers": held[id] ?? [], "handles": handles(id)]
        }
    }

    /// What another device does to a light meanwhile.
    func change(_ id: String, to timers: [[String: Any]]) { lock.withLock { held[id] = timers } }

    private func handles(_ id: String) -> [String] {
        held[id, default: []].map { "\($0["time"] ?? "") \($0["action"] ?? "") \($0["paused"] as? Bool ?? false)" }
    }

    static func timer(_ time: String, _ action: String = "on") -> [String: Any] {
        ["active": true, "paused": false, "time": time, "days": ["mon"], "action": action]
    }
}

@MainActor
final class SharedLightTimersTests: XCTestCase {
    private func light(_ id: String) -> Device {
        Device(id: id, name: id, ip: "192.168.1.11", version: "10", category: "briturn", group: "Lounge", online: true)
    }

    private func make(_ held: [String: [[String: Any]]]) -> (DeviceStore, LightsBridge, [Device]) {
        let bridge = LightsBridge(held)
        let store = DeviceStore(bridge: bridge, defaults: UserDefaults(suiteName: "SharedLightTimersTests-\(UUID())")!)
        let lights = held.keys.sorted().map(light)
        store.bridgeRoster = lights
        store.rebuildBriturnRoster()
        return (store, bridge, lights)
    }

    /// The fault: one light's list was written over the others'.
    func testSavingAGroupKeepsWhatOnlyOneLightHolds() async throws {
        let (store, bridge, lights) = make(["a": [LightsBridge.timer("07:00"), LightsBridge.timer("19:00")],
                                            "b": [LightsBridge.timer("19:00"), LightsBridge.timer("23:00", "off")]])
        let loaded = await store.loadTimers(of: lights)
        var shared = try XCTUnwrap(loaded)
        var steps: [Int] = []
        _ = await store.loadTimers(of: lights) { steps.append($0.lightIDs.count) }
        XCTAssertEqual(steps, [1, 2])
        XCTAssertEqual(shared.timers.map(\.time), ["07:00", "19:00", "23:00"])
        XCTAssertEqual(shared.timers.map(shared.holderCount), [1, 2, 1])
        var edited = shared.timers
        edited[1].time = "20:00"
        edited.append(.init(time: "12:00", days: ["mon"], action: "on"))
        let done = await store.saveTimers(edited, from: &shared, to: lights)
        XCTAssertTrue(done)
        XCTAssertEqual(bridge.times("a"), ["07:00", "20:00", "12:00"])
        XCTAssertEqual(bridge.times("b"), ["20:00", "23:00", "12:00"])
    }

    func testOnlyTheLightsConcernedAreWritten() async throws {
        let (store, bridge, lights) = make(["a": [LightsBridge.timer("07:00"), LightsBridge.timer("19:00")],
                                            "b": [LightsBridge.timer("19:00")]])
        let loaded = await store.loadTimers(of: lights)
        var shared = try XCTUnwrap(loaded)
        let unchanged = await store.saveTimers(shared.timers, from: &shared, to: lights)
        XCTAssertTrue(unchanged)
        XCTAssertEqual(bridge.writes, [])
        let removed = await store.saveTimers(Array(shared.timers.dropFirst()), from: &shared, to: lights)
        XCTAssertTrue(removed)
        XCTAssertEqual(bridge.writes, ["a"])
        XCTAssertEqual(bridge.times("a"), ["19:00"])
    }

    func testALightThatStoresTheSameTimersInAnotherOrderIsLeftAlone() async throws {
        let (store, bridge, lights) = make(["a": [LightsBridge.timer("07:00")],
                                            "b": [LightsBridge.timer("06:00"), LightsBridge.timer("07:00")]])
        let loaded = await store.loadTimers(of: lights)
        var shared = try XCTUnwrap(loaded)
        XCTAssertEqual(shared.timers.map(\.time), ["07:00", "06:00"])
        let done = await store.saveTimers(shared.timers, from: &shared, to: lights)
        XCTAssertTrue(done)
        XCTAssertEqual(bridge.writes, [])
    }

    /// A panel that read a light before another save reached it must not put the old list back.
    func testAnUneditedListReadEarlierIsNotWrittenBack() async throws {
        let (store, bridge, lights) = make(["a": [], "b": []])
        let first = await store.loadTimers(of: lights), second = await store.loadTimers(of: lights)
        var saving = try XCTUnwrap(first), stale = try XCTUnwrap(second)
        let added = await store.saveTimers([.init(time: "12:00", days: ["mon"], action: "on")], from: &saving, to: lights)
        XCTAssertTrue(added)
        let unedited = await store.saveTimers(stale.timers, from: &stale, to: lights)
        XCTAssertTrue(unedited)
        XCTAssertEqual(bridge.times("b"), ["12:00"])
    }

    /// The iPhone changed one light while the panel was open: that light keeps the change, the other takes the save.
    func testASaveDoesNotOverwriteAChangeMadeElsewhereSince() async throws {
        let (store, bridge, lights) = make(["a": [LightsBridge.timer("19:00")], "b": [LightsBridge.timer("19:00")]])
        let loaded = await store.loadTimers(of: lights)
        var shared = try XCTUnwrap(loaded)
        bridge.change("a", to: [LightsBridge.timer("21:00")])
        // Another read of the same light must not make the panel's older list count as current.
        await store.loadBriturnTimers(for: lights[0])
        let edited = shared.timers + [.init(time: "12:00", days: ["mon"], action: "on")]
        let refused = await store.saveTimers(edited, from: &shared, to: lights)
        XCTAssertFalse(refused)
        XCTAssertEqual(bridge.times("a"), ["21:00"])
        XCTAssertEqual(bridge.times("b"), ["19:00", "12:00"])
        XCTAssertEqual(store.briturnTimersError["a"], "changed")
        XCTAssertNil(store.briturnTimersError["b"])
        // The light that took it can be saved again without a new read.
        let again = await store.saveTimers(Array(edited.dropFirst()), from: &shared, to: lights)
        XCTAssertFalse(again)
        XCTAssertEqual(bridge.times("b"), ["12:00"])
        let reloaded = await store.loadTimers(of: lights)
        shared = try XCTUnwrap(reloaded)
        let done = await store.saveTimers([], from: &shared, to: lights)
        XCTAssertTrue(done)
        XCTAssertEqual(bridge.times("a"), [])
    }

    /// Its own timers are unknown, so writing it could lose them.
    func testALightThatWasNotReadIsNeverWritten() async throws {
        let (store, bridge, lights) = make(["a": [LightsBridge.timer("07:00")], "b": [LightsBridge.timer("19:00")]])
        bridge.silence(["a"])
        let loaded = await store.loadTimers(of: lights)
        var shared = try XCTUnwrap(loaded)
        XCTAssertEqual(shared.lightIDs, ["b"])
        bridge.silence([])
        let done = await store.saveTimers([], from: &shared, to: lights)
        XCTAssertTrue(done)
        XCTAssertEqual(bridge.writes, ["b"])
        XCTAssertEqual(bridge.times("a"), ["07:00"])
        bridge.silence(["a", "b"])
        let none = await store.loadTimers(of: lights)
        XCTAssertNil(none)
    }

    func testSavingAgainAfterOneLightFailedWritesOnlyThatLight() async throws {
        let (store, bridge, lights) = make(["a": [], "b": []])
        let loaded = await store.loadTimers(of: lights)
        var shared = try XCTUnwrap(loaded)
        let edited = [DeviceStore.BriturnTimer(time: "12:00", days: ["mon"], action: "on")]
        bridge.silence(["b"])
        XCTAssertEqual(shared.unsaved(in: edited), ["a", "b"])
        let half = await store.saveTimers(edited, from: &shared, to: lights)
        XCTAssertFalse(half)
        XCTAssertEqual(shared.unsaved(in: edited), ["b"])
        XCTAssertNotNil(store.briturnTimersError["b"])
        bridge.silence([])
        let done = await store.saveTimers(edited, from: &shared, to: lights)
        XCTAssertTrue(done)
        XCTAssertEqual(bridge.writes.sorted(), ["a", "b"])
        XCTAssertEqual(bridge.times("b"), ["12:00"])
    }

    /// One light missed a new timer: adding it again, even twice, reaches only that light.
    func testAddingATimerThatSomeLightsHoldGivesItOnlyToTheOthers() async throws {
        let (store, bridge, lights) = make(["a": [LightsBridge.timer("19:00")],
                                            "b": [LightsBridge.timer("19:00"), LightsBridge.timer("12:00")]])
        let loaded = await store.loadTimers(of: lights)
        var shared = try XCTUnwrap(loaded)
        let again = (1...2).map { _ in DeviceStore.BriturnTimer(time: "12:00", days: ["mon"], action: "on") }
        let done = await store.saveTimers(shared.timers + again, from: &shared, to: lights)
        XCTAssertTrue(done)
        XCTAssertEqual(bridge.writes, ["a"])
        XCTAssertEqual(bridge.times("a"), ["19:00", "12:00"])
        XCTAssertEqual(bridge.times("b"), ["19:00", "12:00"])
        // Another action at the same time is another timer.
        let off = DeviceStore.BriturnTimer(time: "12:00", days: ["mon"], action: "off")
        XCTAssertEqual(shared.timers(of: "b", in: shared.timers + [off]).count, 3)
    }

    func testRoomIsCountedPerLight() {
        func timers(_ hours: ClosedRange<Int>) -> [DeviceStore.BriturnTimer] {
            hours.map { .init(time: "\($0):00", days: ["mon"], action: "on") }
        }
        let apart = SharedLightTimers([.init(lightID: "a", timers: timers(10...13)), .init(lightID: "b", timers: timers(14...18))])
        XCTAssertEqual(apart.timers.count, 9)
        XCTAssertTrue(apart.hasRoom(in: apart.timers))
        XCTAssertFalse(apart.hasRoom(in: apart.timers + timers(20...20)))
    }

    func testATimerStoredTwiceInOneLightStaysTwice() {
        let twice = [DeviceStore.BriturnTimer(time: "07:00", days: ["mon"], action: "on"),
                     DeviceStore.BriturnTimer(time: "07:00", days: ["mon"], action: "on")]
        let once = [DeviceStore.BriturnTimer(time: "07:00", days: ["mon"], action: "on")]
        let shared = SharedLightTimers([.init(lightID: "a", timers: twice), .init(lightID: "b", timers: once)])
        XCTAssertEqual(shared.timers.map(shared.holderCount), [2, 1])
        XCTAssertEqual(shared.timers(of: "a", in: shared.timers).count, 2)
        XCTAssertEqual(shared.timers(of: "b", in: shared.timers).count, 1)
    }
}
