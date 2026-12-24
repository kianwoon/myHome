// baseline-guard:allow new source file, no prior baseline
// The engine behind SceneRunner: a scene's steps split into stages at each
// "Wait" step. A stage runs the existing way (devices in parallel up to
// SceneStepExecuting.sceneParallelDevices, each device's steps in listed
// order); between stages the injected sleeper pauses. A definite failure
// blocks that device's LATER steps, even in a later stage, but never stops the
// other devices or the later stages. Cancelling skips every step not yet sent.
// Waits are not outcomes: they never count as failed, unconfirmed or missing.
// A device that does not answer yet (just powered on, rejoining the network)
// does not fail its stage: its steps are held, the other devices run, and the
// held steps follow once it answers, before the next stage starts. When only
// some lights of a group are silent, the group goes on and those are retried.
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
        /// The steps still to run because the device, or part of a group, did not answer yet.
        var held: [PendingStep] = []
        /// It was waited for and part of it never answered: later stages do not wait again.
        var gaveUp = false
    }

    private struct PendingStep {
        let index: Int
        let step: SceneStep
        /// How the step went so far; nil while it has not been tried.
        var report: SceneStepReport?
    }

    private struct HeldDevice {
        let deviceId: String
        let steps: [PendingStep]
    }

    private let name: String
    private let stages: [Stage]
    private let executor: SceneStepExecuting
    private let sleeper: SceneSleeper
    private let origin: CommandOrigin
    private let onWait: (@MainActor (Int?) -> Void)?
    private var collected: [(index: Int, outcome: SceneStepOutcome)] = []
    private var blockedDevices = Set<String>()
    private var gaveUpDevices = Set<String>()
    /// Devices of the stage just run that did not answer yet, with their steps.
    private var held: [HeldDevice] = []

    /// Later stages, or devices still to come online.
    var hasMore: Bool { stages.count > 1 || !held.isEmpty }
    var heldNames: [String] { held.map { executor.sceneDeviceName($0.deviceId) ?? SceneRunner.unknownDeviceName } }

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
        await runHeld()
        for index in 1..<stages.count {
            if Task.isCancelled {
                skipRemaining(from: index)
                break
            }
            onWait?(stages[index].waitBefore)
            await sleeper(stages[index].waitBefore)
            onWait?(nil)
            if Task.isCancelled {
                skipRemaining(from: index)
                break
            }
            await runStage(index)
            await runHeld()
        }
        return result()
    }

    /// Waits for the devices the stage held back, then runs their steps. All of them wait at the same
    /// time, in one window that begins now.
    private func runHeld() async {
        guard !held.isEmpty else { return }
        let waiting = held
        held = []
        let executor = self.executor
        let sleeper = self.sleeper
        let origin = self.origin
        let start = Date()
        onWait?(executor.sceneRetrySeconds)
        await withTaskGroup(of: DeviceRun.self) { group in
            for device in waiting {
                group.addTask { @MainActor in
                    await Self.finishHeld(device, since: start, executor: executor, sleeper: sleeper, origin: origin)
                }
            }
            for await finished in group { collect(finished) }
        }
        onWait?(nil)
    }

    /// One held device: wait until it, or part of a group, can be reached, run its steps, and again for whatever is
    /// still silent, until the window is over. Then each step keeps how it last ended, and steps never tried are skipped.
    private static func finishHeld(_ device: HeldDevice, since start: Date, executor: SceneStepExecuting,
                                   sleeper: @escaping SceneSleeper, origin: CommandOrigin) async -> DeviceRun {
        var steps = device.steps
        var outcomes: [(Int, SceneStepOutcome)] = []
        while true {
            var silent: [String] = []
            for id in steps.compactMap(\.report).flatMap(\.unanswered) where !silent.contains(id) { silent.append(id) }
            let reachable = await executor.waitForSceneDevices(silent, since: start, sleeper: sleeper)
            guard !reachable.isEmpty else { break }
            let run = await runDevice(device.deviceId, steps: steps, blocked: false, mayHold: true, reachable: reachable,
                                      executor: executor, origin: origin)
            outcomes += run.outcomes
            guard !run.held.isEmpty else { return DeviceRun(deviceId: device.deviceId, outcomes: outcomes, blocked: run.blocked) }
            steps = run.held
        }
        // A group some of whose lights did answer goes on in the later stages; a device that never did is skipped there.
        let blocked = !steps.contains { $0.report?.partlyAnswered == true }
        for item in steps {
            let status: SceneStepReport
            if Task.isCancelled {
                status = SceneStepReport(status: .failed(.skipped))
            } else if item.step.action.command == nil {
                status = SceneStepReport(status: .failed(.cannotDo), detail: item.step.action.summary)
            } else {
                status = item.report ?? SceneStepReport(status: .failed(.skipped))
            }
            outcomes.append((item.index, outcome(of: item.step, deviceId: device.deviceId, report: status,
                                                 name: executor.sceneDeviceName(device.deviceId))))
        }
        return DeviceRun(deviceId: device.deviceId, outcomes: outcomes, blocked: blocked, gaveUp: true)
    }

    private func collect(_ run: DeviceRun) {
        collected.append(contentsOf: run.outcomes.map { ($0.0, $0.1) })
        if run.blocked { blockedDevices.insert(run.deviceId) }
        if run.gaveUp { gaveUpDevices.insert(run.deviceId) }
        if !run.held.isEmpty { held.append(HeldDevice(deviceId: run.deviceId, steps: run.held)) }
    }

    /// Marks the held steps and every step of the stages from `first` on as skipped (cancelled).
    func skipRemaining(from first: Int) {
        let later = first < stages.count ? stages[first...].flatMap(\.steps) : []
        for (index, step) in held.flatMap(\.steps).map({ ($0.index, $0.step) }) + later {
            let outcome = SceneStepOutcome(stepId: step.id, deviceId: step.deviceId,
                                           deviceName: executor.sceneDeviceName(step.deviceId) ?? SceneRunner.unknownDeviceName,
                                           action: step.action, status: .failed(.skipped), detail: "")
            collected.append((index, outcome))
        }
        held = []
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
        let gaveUpBefore = gaveUpDevices
        let width = max(executor.sceneParallelDevices, 1)
        await withTaskGroup(of: DeviceRun.self) { group in
            var next = 0
            func startNext() {
                guard next < order.count else { return }
                let deviceId = order[next]
                var steps = (byDevice[deviceId] ?? []).map { PendingStep(index: $0.index, step: $0.step) }
                let blocked = blockedBefore.contains(deviceId)
                let mayHold = !gaveUpBefore.contains(deviceId)
                next += 1
                group.addTask { @MainActor in
                    if !blocked, mayHold, let first = steps.firstIndex(where: { $0.step.action.command != nil }),
                       let command = steps[first].step.action.command,
                       await !executor.sceneDeviceAnswers(deviceId, for: command) {
                        var report = SceneStepReport(status: .failed(.offline), deviceName: executor.sceneDeviceName(deviceId))
                        report.unanswered = [deviceId]
                        steps[first].report = report
                        return DeviceRun(deviceId: deviceId, outcomes: [], blocked: false, held: steps)
                    }
                    return await Self.runDevice(deviceId, steps: steps, blocked: blocked, mayHold: mayHold, reachable: [],
                                                executor: executor, origin: origin)
                }
            }
            for _ in 0..<min(width, order.count) { startNext() }
            while let finished = await group.next() {
                collect(finished)
                startNext()
            }
        }
    }

    /// One device's steps, strictly in order. With `mayHold`, a step nothing answered is held with the ones after it
    /// (only that step when part of a group did answer). `reachable`: the devices a step tried before is retried on.
    private static func runDevice(_ deviceId: String, steps: [PendingStep], blocked alreadyBlocked: Bool, mayHold: Bool,
                                  reachable: [String], executor: SceneStepExecuting, origin: CommandOrigin) async -> DeviceRun {
        var outcomes: [(Int, SceneStepOutcome)] = []
        var held: [PendingStep] = []
        var knownName = executor.sceneDeviceName(deviceId)
        var blocked = alreadyBlocked
        for (position, item) in steps.enumerated() {
            let step = item.step
            let report: SceneStepReport
            if blocked || Task.isCancelled {
                report = SceneStepReport(status: .failed(.skipped), deviceName: knownName)
            } else if let command = step.action.command {
                if let previous = item.report {
                    report = await executor.retrySceneStep(command, deviceId: deviceId, after: previous, reachable: reachable, origin: origin)
                } else {
                    report = await executor.executeSceneStep(command, deviceId: deviceId, origin: origin)
                }
                if let reported = report.deviceName { knownName = reported }
                if mayHold, !report.unanswered.isEmpty {
                    held.append(PendingStep(index: item.index, step: step, report: report))
                    if report.partlyAnswered { continue }
                    held += steps[(position + 1)...]
                    break
                }
                // Only a definite failure blocks the device's next steps. A
                // transport failure with an unknown outcome (a speaker slow to
                // wake) may still have landed, so the next step is tried.
                if case .failed(let failure) = report.status, failure != .noResponse, !report.partlyAnswered { blocked = true }
            } else {
                // Made on another device and only kept here: said, never skipped in silence. Nothing
                // was tried on the device, so its other steps still run.
                report = SceneStepReport(status: .failed(.cannotDo), deviceName: knownName, detail: step.action.summary)
            }
            outcomes.append((item.index, outcome(of: step, deviceId: deviceId, report: report, name: knownName)))
        }
        return DeviceRun(deviceId: deviceId, outcomes: outcomes, blocked: blocked, held: held)
    }

    private static func outcome(of step: SceneStep, deviceId: String, report: SceneStepReport, name: String?) -> SceneStepOutcome {
        SceneStepOutcome(stepId: step.id, deviceId: deviceId, deviceName: name ?? SceneRunner.unknownDeviceName,
                         action: step.action, status: report.status, detail: report.detail)
    }
}
