// baseline-guard:allow new test file, no prior baseline
import Foundation
import KEFControl
import XCTest
@testable import MyHomeCore

/// A scene waits for a speaker that was just powered on instead of skipping it.
@MainActor
final class SceneSpeakerWakeTests: XCTestCase {
    private var store: DeviceStore!
    private var speaker: FakeKEFSpeaker!
    private var device: Device { store.kefSpeakerDevices[0] }

    override func setUp() async throws {
        let defaults = UserDefaults(suiteName: "SceneSpeakerWakeTests-\(UUID())")!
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

    private func controller(window: Int = 90) -> DeviceController {
        DeviceController(store: store, config: ControlConfig(verifyTimeout: 1, settleInterval: 0.01, offlineRecheckAttempts: 1,
                                                             speakerWake: SpeakerWake(retrySeconds: 1, windowSeconds: window)))
    }

    private var scene: HomeScene {
        HomeScene(name: "Study", steps: [SceneStep(deviceId: device.id, action: .power(true)),
                                         SceneStep(deviceId: device.id, action: .input("analog"))])
    }

    private var writes: [String] { speaker.calls.filter { $0 != "read" } }

    func testStepsRunInOrderOnceTheSpeakerAnswers() async {
        let speaker = self.speaker!
        let runner = SceneRunner(controller: controller(), sleeper: { _ in speaker.readFailure = nil })
        let started = await runner.start(scene, origin: .voice)
        XCTAssertTrue(started.continues, "the caller is not blocked while the speaker starts")
        XCTAssertTrue(started.first.outcomes.isEmpty)
        let whole = await started.rest!.value
        XCTAssertTrue(whole.allSent, whole.detailText)
        XCTAssertEqual(writes, ["power:true", "input:analog"])
    }

    func testSpeakerThatIsBackUpRunsAtOnceDespiteTheOfflineFlag() async {
        speaker.readFailure = nil
        let started = await SceneRunner(controller: controller()).start(scene, origin: .voice)
        XCTAssertFalse(started.continues)
        XCTAssertTrue(started.first.allSent, started.first.detailText)
    }

    func testSpeakerThatNeverAnswersIsOfflineOnce() async {
        let result = await SceneRunner(controller: controller(window: 0)).run(scene, origin: .dashboard)
        XCTAssertEqual(result.outcomes.map(\.status), [.failed(.offline), .failed(.skipped)])
        XCTAssertEqual(result.spokenText, "Study didn't run, LS speaker is offline")
        XCTAssertTrue(writes.isEmpty)
    }

    func testPowerOffDoesNotWait() async {
        let off = HomeScene(name: "Night", steps: [SceneStep(deviceId: device.id, action: .power(false))])
        let started = await SceneRunner(controller: controller()).start(off, origin: .dashboard)
        XCTAssertFalse(started.continues)
        XCTAssertEqual(started.first.outcomes.map(\.status), [.failed(.offline)])
    }

    func testStopEndsTheWaitAndSendsNothing() async {
        let registry = SceneRunRegistry()
        let scene = self.scene
        let started = await registry.start(scene, runner: SceneRunner(controller: controller()), origin: .dashboard)
        for _ in 0..<200 where registry.waitState(scene.id) == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(registry.waitState(scene.id)?.seconds, 90)
        let stoppedAt = Date()
        registry.cancel(scene.id)
        let whole = await started.rest!.value
        XCTAssertLessThan(Date().timeIntervalSince(stoppedAt), 5)
        XCTAssertEqual(whole.outcomes.map(\.status), [.failed(.skipped), .failed(.skipped)])
        XCTAssertTrue(writes.isEmpty)
    }

    func testWindowBoundsTheTriesAndDefaultsAreClamped() async {
        var clock = Date()
        let start = clock
        var tries = 0
        let answered = await SpeakerWake(retrySeconds: 10, windowSeconds: 30).untilAnswering(
            since: start, now: { clock }, sleep: { clock.addTimeInterval(TimeInterval($0)) }, answers: { tries += 1; return false })
        XCTAssertFalse(answered)
        XCTAssertEqual(tries, 4, "at 0, 10, 20 and 30 s")

        let defaults = UserDefaults(suiteName: "SceneSpeakerWakeTests-defaults-\(UUID())")!
        XCTAssertEqual(SpeakerWake.fromDefaults(defaults), .defaults)
        defaults.set(0, forKey: SpeakerWake.retryKey)
        XCTAssertEqual(SpeakerWake.fromDefaults(defaults).retrySeconds, SpeakerWake.retryRange.lowerBound)
    }
}
