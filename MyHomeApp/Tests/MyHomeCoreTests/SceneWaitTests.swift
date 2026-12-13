// baseline-guard:allow new test file, no prior baseline
import Foundation
import XCTest
@testable import MyHomeCore

/// A sleeper the test controls: every call records its seconds and parks until `open()` or until its task is cancelled.
private final class SleepGate: @unchecked Sendable {
    private let lock = NSLock()
    private var parked: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var recorded: [Int] = []
    private var opened = false

    var seconds: [Int] { lock.lock(); defer { lock.unlock() }; return recorded }

    var sleeper: SceneSleeper { { [self] seconds in await self.sleep(seconds) } }

    private func record(_ seconds: Int) { lock.lock(); recorded.append(seconds); lock.unlock() }

    private func park(_ id: UUID, _ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        if opened { lock.unlock(); continuation.resume(); return }
        parked[id] = continuation
        lock.unlock()
    }

    private func release(_ id: UUID) {
        lock.lock(); let continuation = parked.removeValue(forKey: id); lock.unlock()
        continuation?.resume()
    }

    func sleep(_ seconds: Int) async {
        record(seconds)
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { park(id, $0) }
        } onCancel: {
            release(id)
        }
    }

    func open() {
        lock.lock(); opened = true; let all = parked; parked = [:]; lock.unlock()
        for continuation in all.values { continuation.resume() }
    }
}

/// Records every step in order, with the sleeper's calls in the same log.
@MainActor
private final class WaitExecutor: SceneStepExecuting {
    var names: [String: String] = [:]
    var statuses: [String: SceneStepStatus] = [:]
    var delays: [String: UInt64] = [:]
    private(set) var events: [String] = []

    var sceneParallelDevices: Int { 4 }
    func sceneDeviceName(_ deviceId: String) -> String? { names[deviceId] }
    func log(_ event: String) { events.append(event) }

    func executeSceneStep(_ command: DeviceCommand, deviceId: String, origin: CommandOrigin) async -> SceneStepReport {
        events.append("start \(deviceId)")
        if let delay = delays[deviceId] { try? await Task.sleep(nanoseconds: delay) }
        events.append("end \(deviceId)")
        return SceneStepReport(status: statuses[deviceId] ?? .done, deviceName: names[deviceId])
    }
}

@MainActor
final class SceneWaitTests: XCTestCase {
    private let fanStep = SceneStep(deviceId: "fan", action: .power(true))
    private let lampStep = SceneStep(deviceId: "lamp", action: .power(true))
    private let fanOff = SceneStep(deviceId: "fan", action: .power(false))

    private func executor() -> WaitExecutor {
        let executor = WaitExecutor()
        executor.names = ["fan": "Fan", "lamp": "Lamp"]
        return executor
    }

    /// Waits (bounded) until `condition` holds; the runner and sleeper run on other tasks.
    private func eventually(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    // MARK: Model

    func testSceneSavedBeforeWaitsExistedStillDecodesAndEncodesWithoutTheKey() throws {
        let legacy = #"""
        {"id":"00000000-0000-0000-0000-0000000000A1","name":"Study","steps":
         [{"id":"00000000-0000-0000-0000-0000000000B1","deviceId":"fan-1","action":{"power":{"_0":true}}}]}
        """#
        let scene = try JSONDecoder().decode(HomeScene.self, from: Data(legacy.utf8))
        XCTAssertEqual(scene.steps.count, 1)
        XCTAssertNil(scene.steps[0].waitSeconds)
        XCTAssertFalse(scene.steps[0].isWait)
        let encoded = String(decoding: try JSONEncoder().encode(scene), as: UTF8.self)
        XCTAssertFalse(encoded.contains("waitSeconds"), "a device step stays compact: \(encoded)")
    }

    func testWaitStepRoundTrips() throws {
        let scene = HomeScene(name: "Breeze", steps: [fanStep, .wait(seconds: 20), lampStep])
        let decoded = try JSONDecoder().decode(HomeScene.self, from: JSONEncoder().encode(scene))
        XCTAssertEqual(decoded, scene)
        XCTAssertEqual(decoded.steps.map(\.isWait), [false, true, false])
        XCTAssertEqual(decoded.steps[1].waitSeconds, 20)
        XCTAssertEqual(decoded.steps[1].deviceId, "")
        XCTAssertEqual(decoded.deviceSteps.count, 2)
    }

    func testWaitIsHeldToTheConfiguredRange() {
        XCTAssertEqual(SceneStep.wait(seconds: 99_999).waitSeconds, AppSettings.sceneWaitSecondsRange.upperBound)
        XCTAssertEqual(SceneStep.wait(seconds: -5).waitSeconds, AppSettings.sceneWaitSecondsRange.lowerBound)
        XCTAssertEqual(AppSettings.defaultSceneWaitSeconds, 20)
        XCTAssertEqual(AppSettings.sceneWaitSecondsRange.upperBound, 600)
    }

    func testStagesSplitAtWaitsAndMergeOddOnes() {
        let scene = HomeScene(name: "Odd", steps: [.wait(seconds: 5), fanStep, .wait(seconds: 3), .wait(seconds: 4), lampStep, .wait(seconds: 9)])
        let stages = SceneStagedRun.stages(of: scene)
        XCTAssertEqual(stages.map(\.waitBefore), [0, 5, 7], "a leading wait leaves an empty first stage; consecutive waits add up")
        XCTAssertEqual(stages.map { $0.steps.map(\.index) }, [[], [1], [4]], "original step indices are kept; the trailing wait is dropped")
        let long = HomeScene(name: "Long", steps: [fanStep, SceneStep.wait(seconds: 500), SceneStep.wait(seconds: 500), lampStep])
        XCTAssertEqual(SceneStagedRun.stages(of: long)[1].waitBefore, AppSettings.sceneWaitSecondsRange.upperBound)
    }

    // MARK: Runner

    func testStageTwoStartsOnlyAfterStageOneAndTheSleeper() async {
        let executor = executor()
        executor.delays = ["fan": 30_000_000]
        let runner = SceneRunner(executor: executor, sleeper: { seconds in await executor.log("sleep \(seconds)") })
        let scene = HomeScene(name: "Breeze", steps: [fanStep, SceneStep(deviceId: "other", action: .power(true)), .wait(seconds: 20), lampStep, fanOff])
        let result = await runner.run(scene, origin: .text)
        let events = executor.events
        let sleepAt = events.firstIndex(of: "sleep 20")
        XCTAssertNotNil(sleepAt)
        XCTAssertEqual(events.filter { $0 == "sleep 20" }.count, 1)
        XCTAssertTrue(events.firstIndex(of: "end fan")! < sleepAt!)
        XCTAssertTrue(events.firstIndex(of: "end other")! < sleepAt!)
        XCTAssertTrue(events.firstIndex(of: "start lamp")! > sleepAt!, "stage two starts after the wait: \(events)")
        XCTAssertTrue(events.lastIndex(of: "start fan")! > sleepAt!)
        XCTAssertEqual(result.outcomes.map(\.stepId), [fanStep.id, scene.steps[1].id, lampStep.id, fanOff.id], "listed order, waits are not outcomes")
        XCTAssertTrue(result.allConfirmed)
    }

    func testWaitsNeverCountAsFailedUnconfirmedOrMissing() async {
        let executor = executor()
        executor.statuses = ["fan": .failed(.refused)]
        let runner = SceneRunner(executor: executor, sleeper: { _ in })
        let scene = HomeScene(name: "Mixed", steps: [fanStep, .wait(seconds: 5), lampStep, fanOff])
        let result = await runner.run(scene, origin: .text)
        XCTAssertEqual(result.outcomes.count, 3)
        XCTAssertFalse(result.outcomes.contains { $0.deviceId.isEmpty })
        XCTAssertEqual(result.failures.map(\.name), ["Fan"], "only the fan failed; the wait is not a missing device")
        XCTAssertEqual(result.outcomes.map(\.status), [.failed(.refused), .done, .failed(.skipped)],
                       "the fan's later step is skipped, the other device still runs after the wait")
        XCTAssertEqual(result.sentCount, 1)
        XCTAssertEqual(executor.events.filter { $0 == "start fan" }.count, 1, "the skipped step never reached the device")
    }

    func testStartReturnsAfterStageOneAndRestFinishesTheScene() async {
        let executor = executor()
        let gate = SleepGate()
        let runner = SceneRunner(executor: executor, sleeper: gate.sleeper)
        let scene = HomeScene(name: "Breeze", steps: [fanStep, .wait(seconds: 20), lampStep])
        let started = await runner.start(scene, origin: .text)
        XCTAssertEqual(started.first.outcomes.map(\.deviceId), ["fan"])
        XCTAssertTrue(started.continues)
        XCTAssertFalse(executor.events.contains("start lamp"), "the lamp waits for the sleeper")
        XCTAssertEqual(started.spokenText, "Breeze done, continues after a wait")
        await eventually { gate.seconds == [20] }
        gate.open()
        let whole = await started.rest!.value
        XCTAssertEqual(whole.outcomes.map(\.deviceId), ["fan", "lamp"])
        XCTAssertTrue(whole.allConfirmed)
    }

    func testSceneWithoutAWaitHasNoRest() async {
        let runner = SceneRunner(executor: executor(), sleeper: { _ in })
        let started = await runner.start(HomeScene(name: "Plain", steps: [fanStep, lampStep]), origin: .text)
        XCTAssertNil(started.rest)
        XCTAssertEqual(started.first.outcomes.count, 2)
        XCTAssertEqual(started.spokenText, "Plain done")
    }

    func testCancellingDuringTheWaitSkipsEveryRemainingStep() async {
        let executor = executor()
        let gate = SleepGate()
        let runner = SceneRunner(executor: executor, sleeper: gate.sleeper)
        let scene = HomeScene(name: "Breeze", steps: [fanStep, .wait(seconds: 20), lampStep, fanOff])
        let started = await runner.start(scene, origin: .text)
        await eventually { gate.seconds == [20] }
        started.rest!.cancel()
        let whole = await started.rest!.value
        XCTAssertEqual(whole.outcomes.map(\.status), [.done, .failed(.skipped), .failed(.skipped)])
        XCTAssertFalse(executor.events.contains("start lamp"))
        XCTAssertEqual(executor.events.filter { $0 == "start fan" }.count, 1)
    }

    // MARK: Registry

    func testRegistryTracksTheWaitAndStopCancelsIt() async {
        let executor = executor()
        let gate = SleepGate()
        let registry = SceneRunRegistry()
        let runner = SceneRunner(executor: executor, sleeper: gate.sleeper)
        let scene = HomeScene(name: "Breeze", steps: [fanStep, .wait(seconds: 20), lampStep])
        let started = await registry.start(scene, runner: runner, origin: .text)
        XCTAssertTrue(registry.isRunning(scene.id))
        await eventually { registry.waitState(scene.id)?.seconds == 20 }
        registry.cancel(scene.id)
        XCTAssertFalse(registry.isRunning(scene.id))
        XCTAssertNil(registry.waitState(scene.id))
        let whole = await started.rest!.value
        XCTAssertEqual(whole.outcomes.map(\.status), [.done, .failed(.skipped)])
    }

    func testRerunCancelsThePreviousRunOfTheSameScene() async {
        let executor = executor()
        let gate = SleepGate()
        let registry = SceneRunRegistry()
        let runner = SceneRunner(executor: executor, sleeper: gate.sleeper)
        let scene = HomeScene(name: "Breeze", steps: [fanStep, .wait(seconds: 20), lampStep])
        let first = await registry.start(scene, runner: runner, origin: .text)
        await eventually { gate.seconds.count == 1 }
        let second = await registry.start(scene, runner: runner, origin: .text)
        let previous = await first.rest!.value
        XCTAssertEqual(previous.outcomes.map(\.status), [.done, .failed(.skipped)], "the old run was cancelled")
        XCTAssertTrue(registry.isRunning(scene.id), "the new run is the registered one")
        await eventually { gate.seconds.count == 2 }
        gate.open()
        let whole = await second.rest!.value
        XCTAssertTrue(whole.allConfirmed)
        await eventually { !registry.isRunning(scene.id) }
        XCTAssertEqual(executor.events.filter { $0 == "start lamp" }.count, 1, "the lamp ran once, for the new run only")
    }
}
