// baseline-guard:allow new test file, no prior baseline
import Foundation
import HomeReach
import KEFControl
import NativeBackend
import XCTest
@testable import MyHomeCore

/// The window is real time while most tests' sleepers do not sleep, so it is short.
@MainActor
private func makeController(_ store: DeviceStore, window: Int = 4) -> DeviceController {
    let retry = SceneRetry(speakerSeconds: 1, deviceSeconds: 1, windowSeconds: window)
    return DeviceController(store: store, config: ControlConfig(verifyTimeout: 0.2, settleInterval: 0.01, offlineRecheckAttempts: 1, sceneRetry: retry))
}

/// A scene waits for a speaker that was just powered on instead of skipping it.
@MainActor
final class SceneSpeakerRetryTests: XCTestCase {
    private var store: DeviceStore!
    private var speaker: FakeKEFSpeaker!
    private var device: Device { store.kefSpeakerDevices[0] }

    override func setUp() async throws {
        let defaults = UserDefaults(suiteName: "SceneSpeakerRetryTests-\(UUID())")!
        store = DeviceStore(bridge: NullKEFBridge(), defaults: defaults)
        speaker = FakeKEFSpeaker(state: KEFState(power: .standby, volume: 20, muted: false, input: .wifi, maxVolume: 60))
        var config = KEFConfig.defaults
        config.readbackDelay = 0.01
        config.powerSettleInterval = 0.01
        store.setKEFConfigForTest(config)
        store.setKEFPersistenceForTest(KEFConfigurationStore(defaults: defaults))
        store.setKEFClientFactoryForTest { [speaker] _ in speaker! }
        store.setKEFDiscoverForTest { [] }
        store.addKEFSpeaker(identity: KEFStoreTests.identity, address: "192.0.2.10", name: "LS speaker", room: "Study")
        speaker.readFailure = .timeout
        await store.refreshKEF(device.id)
        XCTAssertEqual(store.reachability(for: device), .offline)
    }

    private var scene: HomeScene {
        HomeScene(name: "Study", steps: [SceneStep(deviceId: device.id, action: .power(true)),
                                         SceneStep(deviceId: device.id, action: .input("analog"))])
    }

    private var writes: [String] { speaker.calls.filter { $0 != "read" } }

    func testStepsRunInOrderOnceTheSpeakerAnswers() async {
        let speaker = self.speaker!
        let runner = SceneRunner(controller: makeController(store), sleeper: { _ in speaker.readFailure = nil })
        let started = await runner.start(scene, origin: .voice)
        XCTAssertTrue(started.continues, "the caller is not blocked while the speaker starts")
        XCTAssertTrue(started.first.outcomes.isEmpty)
        XCTAssertEqual(started.spokenText, "Study started, still trying LS speaker")
        XCTAssertTrue(started.anySent, "not an error while it is being retried")
        let whole = await started.rest!.value
        XCTAssertTrue(whole.allSent, whole.detailText)
        XCTAssertEqual(writes, ["power:true", "input:analog"])
    }

    func testSpeakerThatIsBackUpRunsAtOnceDespiteTheOfflineFlag() async {
        speaker.readFailure = nil
        let started = await SceneRunner(controller: makeController(store)).start(scene, origin: .voice)
        XCTAssertFalse(started.continues)
        XCTAssertTrue(started.first.allSent, started.first.detailText)
    }

    func testSpeakerThatNeverAnswersIsOfflineOnce() async {
        let result = await SceneRunner(controller: makeController(store, window: 0)).run(scene, origin: .dashboard)
        XCTAssertEqual(result.outcomes.map(\.status), [.failed(.offline), .failed(.skipped)])
        XCTAssertEqual(result.spokenText, "Study didn't run, LS speaker is offline")
        XCTAssertTrue(writes.isEmpty)
    }

    func testPowerOffDoesNotWait() async {
        let off = HomeScene(name: "Night", steps: [SceneStep(deviceId: device.id, action: .power(false))])
        let started = await SceneRunner(controller: makeController(store)).start(off, origin: .dashboard)
        XCTAssertFalse(started.continues)
        XCTAssertEqual(started.first.outcomes.map(\.status), [.failed(.offline)])
    }

    func testStopEndsTheWaitAndSendsNothing() async {
        let registry = SceneRunRegistry()
        var late: [String] = []
        registry.onRetryFailed = { text, _ in late.append(text) }
        let scene = self.scene
        let started = await registry.start(scene, runner: SceneRunner(controller: makeController(store, window: 90)), origin: .dashboard)
        for _ in 0..<200 where registry.waitState(scene.id) == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(registry.waitState(scene.id)?.seconds, 90)
        let stoppedAt = Date()
        registry.cancel(scene.id)
        let whole = await started.rest!.value
        XCTAssertLessThan(Date().timeIntervalSince(stoppedAt), 5)
        XCTAssertEqual(whole.outcomes.map(\.status), [.failed(.skipped), .failed(.skipped)])
        XCTAssertTrue(writes.isEmpty)
        await Task.yield()
        XCTAssertTrue(late.isEmpty, "a stopped run is not a device that failed")
    }

    func testWindowBoundsTheTriesAndDefaultsAreClamped() async {
        var clock = Date()
        let start = clock
        var tries = 0
        let answered = await SceneRetry(speakerSeconds: 5, deviceSeconds: 10, windowSeconds: 30).untilAnswering(
            every: 10, since: start, now: { clock }, sleep: { clock.addTimeInterval(TimeInterval($0)) }, answers: { tries += 1; return false })
        XCTAssertFalse(answered)
        XCTAssertEqual(tries, 3, "at 10, 20 and 30 s")

        // The phone was locked, or the Mac asleep, during the pause: nothing is checked or sent hours later.
        clock = start
        tries = 0
        let late = await SceneRetry(speakerSeconds: 5, deviceSeconds: 10, windowSeconds: 30).untilAnswering(
            every: 10, since: start, now: { clock }, sleep: { _ in clock.addTimeInterval(7200) }, answers: { tries += 1; return true })
        XCTAssertFalse(late)
        XCTAssertEqual(tries, 0)
        // The same while a check was under way.
        clock = start
        let lateCheck = await SceneRetry(speakerSeconds: 5, deviceSeconds: 10, windowSeconds: 30).untilAnswering(
            every: 10, since: start, now: { clock }, sleep: { clock.addTimeInterval(TimeInterval($0)) },
            answers: { clock.addTimeInterval(7200); return true })
        XCTAssertFalse(lateCheck)

        let defaults = UserDefaults(suiteName: "SceneRetryTests-defaults-\(UUID())")!
        XCTAssertEqual(SceneRetry.fromDefaults(defaults), .defaults)
        defaults.set(0, forKey: SceneRetry.deviceKey)
        XCTAssertEqual(SceneRetry.fromDefaults(defaults).deviceSeconds, SceneRetry.retryRange.lowerBound)
    }
}

/// A plug on the home network. While `up` is false it behaves as one that is starting: the LAN fails, the cloud takes
/// the write for later and keeps answering with the last value it knew. No network, no radio.
private final class PlugBridge: BridgeSending, @unchecked Sendable {
    private let lock = NSLock()
    private var upFlag = false
    private var kept = false
    private var sent: [Bool] = []
    /// The write is refused outright.
    var refuses = false
    /// While the plug is down, the cloud repeats the value it was sent.
    var echoes = false
    /// Called as a write arrives.
    var onSet: (@MainActor () -> Void)?

    var up: Bool { lock.lock(); defer { lock.unlock() }; return upFlag }
    var sets: [Bool] { lock.lock(); defer { lock.unlock() }; return sent }
    func comeUp(on: Bool = false) { lock.lock(); upFlag = true; kept = on; lock.unlock() }

    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        if payload["cmd"] as? String == "set", let onSet { await onSet() }
        lock.lock()
        defer { lock.unlock() }
        func attempts(_ list: [(String, String)]) -> [[String: Any]] {
            list.map { [NativeBridge.attemptPathKey: $0.0, NativeBridge.attemptResultKey: $0.1] }
        }
        switch payload["cmd"] as? String {
        case "set":
            let value = (payload["dps"] as? [String: Any])?["1"] as? Bool ?? false
            sent.append(value)
            if refuses { return ["ok": false, "error": "bad device id"] }
            guard upFlag else {
                var reply: [String: Any] = ["ok": true, "via": "appapi",
                                            NativeBridge.setAttemptsKey: attempts([("lan", "failed"), ("cloud", "notConfirmed")])]
                if echoes { reply["dps"] = ["1": value] }
                return reply
            }
            kept = value
            return ["ok": true, "confirmed": true, "dps": ["1": value], NativeBridge.setAttemptsKey: attempts([("lan", "confirmed")])]
        case "status":
            return upFlag ? ["ok": true, "dps": ["1": kept]] : ["ok": true, "dps": ["1": kept], "via": "appapi"]
        case "cloudstatus": return ["ok": true, "status": ["plug": upFlag]]
        default: return ["ok": false, "error": "not in this test"]
        }
    }
}

/// The same patience for every other device: Tuya devices and light groups.
@MainActor
final class SceneDeviceRetryTests: XCTestCase {
    private let plug = Device(id: "plug", name: "Fan", ip: "192.0.2.11", version: "3.4", category: "cz", online: true)
    private var on: SceneStep { SceneStep(deviceId: "plug", action: .power(true)) }

    private func plugStore(_ bridge: PlugBridge) -> DeviceStore {
        let store = DeviceStore(bridge: bridge, defaults: UserDefaults(suiteName: "SceneDeviceRetry-\(UUID())")!, reachConfig: TestReach.config)
        store.setRosterForTest([plug])
        store.cloudOnlineForTest("plug", false)
        return store
    }

    func testPlugThatJoinsLaterIsSwitchedOnce() async {
        let bridge = PlugBridge()
        var before = 0
        let runner = SceneRunner(controller: makeController(plugStore(bridge)), sleeper: { _ in
            if !bridge.up { before = bridge.sets.count; bridge.comeUp() }
        })
        let started = await runner.start(HomeScene(name: "Study", steps: [on]), origin: .voice)
        XCTAssertEqual(started.retrying, ["Fan"], started.detailText)
        XCTAssertEqual(started.spokenText, "Study started, still trying Fan")
        let whole = await started.rest!.value
        XCTAssertEqual(whole.outcomes.map(\.status), [.done], whole.detailText)
        XCTAssertEqual(bridge.sets.count, before + 1, "nothing is sent while it is silent, one write once it answers")
    }

    /// Listed online when the write starts, offline by the time it ends (one already listed offline is not sent to).
    func testTheCloudRepeatingTheValueIsNotTheDevicesAnswer() async {
        let bridge = PlugBridge()
        bridge.echoes = true
        let store = plugStore(bridge)
        store.cloudOnlineForTest("plug", true)
        bridge.onSet = { if !bridge.up { store.cloudOnlineForTest("plug", false) } }
        let runner = SceneRunner(controller: makeController(store), sleeper: { _ in bridge.comeUp() })
        let started = await runner.start(HomeScene(name: "Study", steps: [on]), origin: .voice)
        XCTAssertFalse(bridge.sets.isEmpty, "the write went out and was echoed")
        XCTAssertEqual(started.retrying, ["Fan"], started.detailText)
        let before = bridge.sets.count
        let whole = await started.rest!.value
        XCTAssertEqual(whole.outcomes.map(\.status), [.done], whole.detailText)
        XCTAssertEqual(bridge.sets.count, before + 1, "the plug came up switched off, so it is switched once more")
    }

    /// The plug dropped off before the cloud noticed: the write goes out, and the cloud's copy still shows the old value.
    func testWriteThatLandedAfterAllIsNotSentAgain() async {
        let bridge = PlugBridge()
        let store = plugStore(bridge)
        store.cloudOnlineForTest("plug", true)
        var before = 0
        let runner = SceneRunner(controller: makeController(store), sleeper: { _ in
            if !bridge.up { before = bridge.sets.count; bridge.comeUp(on: true) }
        })
        let whole = await runner.run(HomeScene(name: "Study", steps: [on]), origin: .voice)
        XCTAssertEqual(whole.outcomes.map(\.status), [.done], whole.detailText)
        XCTAssertGreaterThan(before, 0)
        XCTAssertEqual(bridge.sets.count, before)
    }

    func testPlugThatNeverJoinsIsReportedAndItsLaterStagesDoNotWaitAgain() async {
        let bridge = PlugBridge()
        let scene = HomeScene(name: "Study", steps: [on, .wait(seconds: 1), SceneStep(deviceId: "plug", action: .power(false))])
        let registry = SceneRunRegistry()
        var late: [String] = []
        registry.onRetryFailed = { text, _ in late.append(text) }
        let started = await registry.start(scene, runner: SceneRunner(controller: makeController(plugStore(bridge), window: 0), sleeper: { _ in }), origin: .voice)
        let whole = await started.rest!.value
        XCTAssertEqual(whole.outcomes.map(\.status), [.failed(.unreachable), .failed(.skipped)])
        XCTAssertFalse(bridge.sets.contains(false))
        for _ in 0..<100 where late.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(late, ["Fan can't be reached"], "the first answer said it was still being tried")
    }

    func testARefusalIsFinalAtOnce() async {
        let bridge = PlugBridge()
        bridge.refuses = true
        bridge.comeUp()
        let store = plugStore(bridge)
        store.cloudOnlineForTest("plug", true)
        let started = await SceneRunner(controller: makeController(store)).start(HomeScene(name: "Study", steps: [on]), origin: .voice)
        XCTAssertFalse(started.continues)
        XCTAssertEqual(started.first.outcomes.map(\.status), [.failed(.refused)])
    }

    func testADeviceSilentForWeeksIsNotWaitedFor() async {
        let store = plugStore(PlugBridge())
        store.updateRecord("plug") { $0.cloudLastReport = Date(timeIntervalSinceNow: -60 * 86_400) }
        let started = await SceneRunner(controller: makeController(store)).start(HomeScene(name: "Study", steps: [on]), origin: .voice)
        XCTAssertFalse(started.continues)
        XCTAssertFalse(started.first.anySent)
    }

    func testScheduledRunSaysHowTheRetryEnded() async throws {
        let suite = "SceneRetrySchedule-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scenes = SceneStore(defaults: defaults, announceDelay: 0)
        scenes.add(HomeScene(name: "Study", steps: [on], triggers: [SceneTrigger(hour: 12, minute: 0)]))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let noon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12)))
        var clock = noon.addingTimeInterval(-60)
        var fire: (@MainActor () -> Void)?
        let runner = SceneRunner(controller: makeController(plugStore(PlugBridge()), window: 0), sleeper: { _ in })
        let scheduler = SceneScheduler(store: scenes, defaults: defaults, now: { clock }, calendar: { calendar },
                                       config: { SceneTriggerConfig(grace: 600, announce: true, timerSlack: 0) },
                                       makeTimer: { _, _, action in fire = action; return {} },
                                       run: { await runner.start($0, origin: .schedule) })
        var said: [String] = []
        scheduler.onAnnounce = { said.append($0.spokenText) }
        scheduler.start()
        clock = noon.addingTimeInterval(1)
        fire?()
        await scheduler.settle()
        for _ in 0..<200 where said.count < 2 { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(said, ["Study started, still trying Fan", "Study didn't run, Fan can't be reached"])
        XCTAssertEqual(scheduler.lastRun?.continues, false)
        XCTAssertEqual(scheduler.lastRun?.result.outcomes.map(\.status), [.failed(.unreachable)])
    }

    // MARK: Light groups

    /// Two Bluetooth lights of one group; `live` are the ones heard now.
    private final class Lights: @unchecked Sendable { var live: Set<String> = []; var sent: [String] = [] }

    private func lightStore(_ lights: Lights) -> DeviceStore {
        let store = DeviceStore(bridge: PlugBridge(), defaults: UserDefaults(suiteName: "SceneLightRetry-\(UUID())")!, reachConfig: TestReach.config)
        let devices = ["a", "b"].map { Device(id: $0, name: "Lamp \($0)", ip: "", version: "3.3", category: "briturn", group: "Desk", online: false) }
        store.setRosterForTest(devices)
        for device in devices { store.bleFallbackIDs.insert(device.id); store.bleKeysByDeviceID[device.id] = ["ble-\(device.id)"] }
        store.bleLiveHook = { lights.live.contains($0) }
        store.briturnBLESendHook = { key, _ in lights.sent.append(key) }
        store.bleStateReadHook = { _ in DeviceStore.BriturnState(on: true, rawPower: 0x23, mode: 97, r: 0, g: 0, b: 0, w: 255) }
        return store
    }

    private var groupScene: HomeScene {
        HomeScene(name: "Desk", steps: [SceneStep(deviceId: SceneStep.groupTarget("Desk"), action: .power(true))])
    }

    func testOnlyTheSilentLightOfAGroupIsRetried() async {
        let lights = Lights()
        lights.live = ["ble-a"]
        let store = lightStore(lights)
        // Setting the hook again drops what the store remembers about who is in range.
        let runner = SceneRunner(controller: makeController(store), sleeper: { _ in
            await MainActor.run { store.bleLiveHook = { _ in true } }
        })
        let started = await runner.start(groupScene, origin: .voice)
        XCTAssertEqual(Set(lights.sent), ["ble-a"])
        XCTAssertEqual(started.retrying.count, 1)
        lights.sent = []
        let whole = await started.rest!.value
        XCTAssertEqual(Set(lights.sent), ["ble-b"], "the light that answered is left alone")
        XCTAssertTrue(whole.allSent, whole.detailText)
    }

    func testADeadLightDoesNotStopTheGroupsLaterStages() async {
        let lights = Lights()
        lights.live = ["ble-a"]
        var scene = groupScene
        scene.steps += [.wait(seconds: 1), SceneStep(deviceId: SceneStep.groupTarget("Desk"), action: .power(true))]
        let whole = await SceneRunner(controller: makeController(lightStore(lights), window: 0), sleeper: { _ in lights.sent = [] }).run(scene, origin: .voice)
        XCTAssertEqual(whole.outcomes.map(\.status), [.failed(.offline), .failed(.offline)])
        XCTAssertEqual(Set(lights.sent), ["ble-a"], "the living light still took the later stage")
    }

    func testSwitchingOffALightThatIsAlreadyOffTheNetworkDoesNotWait() async {
        let scene = HomeScene(name: "Night", steps: [SceneStep(deviceId: SceneStep.groupTarget("Desk"), action: .power(false))])
        let started = await SceneRunner(controller: makeController(lightStore(Lights()))).start(scene, origin: .voice)
        XCTAssertFalse(started.continues)
    }
}
