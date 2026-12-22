// baseline-guard:allow new source file, no prior baseline
// The engine behind SceneRunner: a scene's steps split into stages at each
// "Wait" step. A stage runs the existing way (devices in parallel up to
// SceneStepExecuting.sceneParallelDevices, each device's steps in listed
// order); between stages the injected sleeper pauses. A definite failure
// blocks that device's LATER steps, even in a later stage, but never stops the
// other devices or the later stages. Cancelling skips every step not yet sent.
// Waits are not outcomes: they never count as failed, unconfirmed or missing.
import Foundation

@MainActor
final class SceneStagedRun {
    /// Steps between two waits, with the original step indices (outcomes keep listed order).
    struct Stage {
        /// Seconds to pause before this stage; 0 for the first.
        var waitBefore = 0
        var steps: [(index: Int, step: SceneStep)] = []
    }

    private struct DeviceRun {
        let deviceId: String
        let outcomes: [(Int, SceneStepOutcome)]
        let blocked: Bool
    }

    private let name: String
    private let stages: [Stage]
    private let executor: SceneStepExecuting
    private let sleeper: SceneSleeper
    private let origin: CommandOrigin
    private let onWait: (@MainActor (Int?) -> Void)?
    private var collected: [(index: Int, outcome: SceneStepOutcome)] = []
    private var blockedDevices = Set<String>()

    var stageCount: Int { stages.count }

    init(scene: HomeScene, executor: SceneStepExecuting, sleeper: @escaping SceneSleeper, origin: CommandOrigin,
         onWait: (@MainActor (Int?) -> Void)?) {
        self.name = scene.displayName
        self.stages = Self.stages(of: scene)
        self.executor = executor
        self.sleeper = sleeper
        self.origin = origin
        self.onWait = onWait
        let deviceCount = Set(scene.steps.filter { !$0.isWait }.map(\.deviceId)).count
        AppLog.control.notice("MyHome: scene run steps=\(scene.steps.count, privacy: .public) devices=\(deviceCount, privacy: .public) stages=\(self.stages.count, privacy: .public) origin=\(origin.rawValue, privacy: .public)")
    }

    /// Stage 0 holds everything before the first wait (empty when the scene
    /// starts with one). Consecutive waits add up (held to the maximum); a
    /// trailing wait has nothing after it and is dropped.
    static func stages(of scene: HomeScene) -> [Stage] {
        var stages = [Stage()]
        var pending = 0
        for (index, step) in scene.steps.enumerated() {
            if let seconds = step.waitSeconds {
                pending = AppSettings.clampedSceneWait(pending + AppSettings.clampedSceneWait(seconds))
                continue
            }
            if pending > 0 {
                stages.append(Stage(waitBefore: pending))
                pending = 0
            }
            stages[stages.count - 1].steps.append((index, step))
        }
        return stages
    }

    /// The outcomes so far, in the scene's step order.
    func result() -> SceneRunResult {
        let result = SceneRunResult(sceneName: name, outcomes: collected.sorted { $0.index < $1.index }.map(\.outcome))
        AppLog.control.notice("MyHome: scene stage done sent=\(result.sentCount, privacy: .public) of \(result.outcomes.count, privacy: .public)")
        return result
    }

    /// Every later stage: pause, then run it. Resolves to the whole run.
    func runRest() async -> SceneRunResult {
        for index in 1..<stages.count {
            onWait?(stages[index].waitBefore)
            await sleeper(stages[index].waitBefore)
            onWait?(nil)
            if Task.isCancelled {
                skipRemaining(from: index)
                break
            }
            await runStage(index)
        }
        return result()
    }

    /// Marks every step of the stages from `first` on as skipped (cancelled).
    func skipRemaining(from first: Int) {
        guard first < stages.count else { return }
        for stage in stages[first...] {
            for (index, step) in stage.steps {
                let outcome = SceneStepOutcome(stepId: step.id, deviceId: step.deviceId,
                                               deviceName: executor.sceneDeviceName(step.deviceId) ?? SceneRunner.unknownDeviceName,
                                               action: step.action, status: .failed(.skipped), detail: "")
                collected.append((index, outcome))
            }
        }
    }

    /// One stage: devices in parallel (capped), each device's steps in order.
    func runStage(_ stageIndex: Int) async {
        // Steps per device, in first-seen device order; each list keeps the listed order.
        var order: [String] = []
        var byDevice: [String: [(index: Int, step: SceneStep)]] = [:]
        for (index, step) in stages[stageIndex].steps {
            if byDevice[step.deviceId] == nil { order.append(step.deviceId) }
            byDevice[step.deviceId, default: []].append((index, step))
        }
        let executor = self.executor
        let origin = self.origin
        let blockedBefore = blockedDevices
        let width = max(executor.sceneParallelDevices, 1)
        await withTaskGroup(of: DeviceRun.self) { group in
            var next = 0
            func startNext() {
                guard next < order.count else { return }
                let deviceId = order[next]
                let steps = byDevice[deviceId] ?? []
                let blocked = blockedBefore.contains(deviceId)
                next += 1
                group.addTask { @MainActor in
                    await Self.runDevice(deviceId, steps: steps, blocked: blocked, executor: executor, origin: origin)
                }
            }
            for _ in 0..<min(width, order.count) { startNext() }
            while let finished = await group.next() {
                collected.append(contentsOf: finished.outcomes.map { ($0.0, $0.1) })
                if finished.blocked { blockedDevices.insert(finished.deviceId) }
                startNext()
            }
        }
    }

    /// One device's steps, strictly in order.
    private static func runDevice(_ deviceId: String, steps: [(index: Int, step: SceneStep)], blocked alreadyBlocked: Bool,
                                  executor: SceneStepExecuting, origin: CommandOrigin) async -> DeviceRun {
        var outcomes: [(Int, SceneStepOutcome)] = []
        var knownName = executor.sceneDeviceName(deviceId)
        var blocked = alreadyBlocked
        for (index, step) in steps {
            let report: SceneStepReport
            if blocked || Task.isCancelled {
                report = SceneStepReport(status: .failed(.skipped), deviceName: knownName)
            } else if let command = step.action.command {
                report = await executor.executeSceneStep(command, deviceId: deviceId, origin: origin)
                if let reported = report.deviceName { knownName = reported }
                // Only a definite failure blocks the device's next steps. A
                // transport failure with an unknown outcome (a speaker slow to
                // wake) may still have landed, so the next step is tried.
                if case .failed(let failure) = report.status, failure != .noResponse { blocked = true }
            } else {
                // Made on another device and only kept here: said, never skipped in silence. Nothing
                // was tried on the device, so its other steps still run.
                report = SceneStepReport(status: .failed(.cannotDo), deviceName: knownName, detail: step.action.summary)
            }
            outcomes.append((index, SceneStepOutcome(stepId: step.id, deviceId: deviceId, deviceName: knownName ?? SceneRunner.unknownDeviceName,
                                                     action: step.action, status: report.status, detail: report.detail)))
        }
        return DeviceRun(deviceId: deviceId, outcomes: outcomes, blocked: blocked)
    }
}
