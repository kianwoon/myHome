import Foundation
import HomeReach
import os

/// One run of a scene: which steps are out, which are held for a silent item, and how each ended.
/// `SceneRunner` says how a single step is sent; this decides when.
@MainActor
final class SceneRun {
    private let runner: SceneRunner
    private let scene: MobileScene
    private let toolbox: HomeToolbox
    private let options: SceneOptions
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "scenes")

    private var blocked = Set<String>()
    private var outcomes: [Int: SceneStepOutcome] = [:]
    private var stopped = false
    /// Steps of items that do not answer yet: the other steps go first, these follow once the item is up.
    private var held: [SceneHeldStep] = []
    /// Light steps that went out and whose lights have yet to say whether they took it.
    private var sent: [SceneSentStep] = []
    /// Items waited for in vain: they are not waited for twice in one run.
    private var gaveUp = Set<String>()

    init(_ scene: MobileScene, by runner: SceneRunner) {
        self.scene = scene
        self.runner = runner
        toolbox = HomeToolbox(context: runner.context)
        options = SceneOptions(context: runner.context)
    }

    func run() async -> SceneRunResult {
        for (index, step) in scene.steps.enumerated() {
            runner.onStep(index + 1)
            await take(index, step)
        }
        if !sent.isEmpty || !held.isEmpty {
            await collectAnswers()
            await finishHeld()
            if Task.isCancelled { stopped = true }
        }
        let ordered = outcomes.sorted { $0.key < $1.key }.map(\.value)
        return SceneRunResult(sceneName: scene.displayName, outcomes: ordered, wasStopped: stopped)
    }

    // MARK: - One step

    /// Takes the next step in the list, after whatever has to be over before it.
    private func take(_ index: Int, _ step: MobileSceneStep) async {
        let target = toolbox.targets.target(key: step.targetKey)
        if runner.needsAnswers(of: sent, before: step, on: target) { await collectAnswers() }
        if case .wait(let requested) = step.action {
            await finishHeld()
            let outcome = await runner.wait(step, requested: requested, options: options)
            if outcome.status == .stopped { stopped = true }
            outcomes[index] = outcome
            // The other devices may have changed the Keep on list during the wait.
            runner.context.sync?.requestArrived()
            return
        }
        // A room step keeps its place after the held steps of the items in it.
        if case .room(let room)? = target {
            let members = Set(room.items.map(\.key))
            if held.flatMap(\.waiting).contains(where: { members.contains($0.key) }) { await finishHeld() }
        }
        if Task.isCancelled { stopped = true }
        await perform(index, step, on: target)
    }

    /// Runs one step now, or skips it, or holds it behind an item that is already waited for.
    private func perform(_ index: Int, _ step: MobileSceneStep, on target: HomeTarget?) async {
        guard !Task.isCancelled, !blocked.contains(step.targetKey) else { return record(index, step, .failed(.skipped)) }
        // The item is already waited for: this step keeps its place behind that.
        if var earlier = held.flatMap(\.waiting).first(where: { $0.key == step.targetKey && !$0.restAnswered }) {
            // Its own action counts, also behind a room that was switched off.
            earlier.wholeOff = false
            held.append(SceneHeldStep(index: index, step: step, waiting: [earlier]))
            return
        }
        if !gaveUp.contains(step.targetKey), let speakerId = options.speakerId(target), case .item(let item)? = target,
           needsWait(speakerId, for: step.action) {
            held.append(SceneHeldStep(index: index, step: step, waiting: [SceneSilentItem(item: item)], status: .failed(.offline)))
            return
        }
        let started = Date()
        let status = await runner.execute(step.action, on: target, toolbox: toolbox)
        if status == .stopped {
            stopped = true
            return record(index, step, status)
        }
        let out = SceneSentStep(index: index, step: step, target: target, status: status, started: started)
        if runner.answersLater(target) { sent.append(out) } else { await conclude(out) }
    }

    private func collectAnswers() async {
        let steps = sent
        sent = []
        for step in steps { await conclude(step) }
    }

    /// Records how a step that went out ended, or holds it when its item is silent.
    private func conclude(_ step: SceneSentStep) async {
        let ended = await runner.settled(step, toolbox: toolbox)
        let silent = runner.joining(ended.silent, lightsHeldBy: held, for: step, after: ended.status)
        let worthWaiting = Task.isCancelled ? [] : silent.filter { !gaveUp.contains($0.key) }
        if worthWaiting.isEmpty {
            record(step.index, step.step, judged(ended.status, anySilent: !silent.isEmpty))
        } else {
            held.append(SceneHeldStep(index: step.index, step: step.step, waiting: worthWaiting, status: ended.status, sent: true))
        }
    }

    private func record(_ index: Int, _ step: MobileSceneStep, _ status: SceneStepStatus) {
        let target = toolbox.targets.target(key: step.targetKey)
        // A Tuya device that answered on no path after every path was tried is a definite failure too:
        // its later steps are skipped instead of each waiting out a full tap.
        if case .failed(let failure) = status, failure.blocksTarget || (failure == .noResponse && isDevice(target)) {
            blocked.insert(step.targetKey)
        }
        outcomes[index] = SceneStepOutcome(
            stepId: step.id, targetKey: step.targetKey,
            targetName: target?.name ?? String(localized: "scene.missingDevice"),
            summary: options.summary(of: step.action, target: target), status: status)
    }

    // MARK: - Held steps

    /// Asks the silent items again and again, in one window for all of them, and runs their steps as they come
    /// up. Then each step keeps how it last ended, and steps that were never tried are skipped.
    private func finishHeld() async {
        guard !held.isEmpty else { return }
        let patience = runner.patience
        let start = Date()
        let deadline = patience.deadline(from: start)
        var lastDeviceCheck = start
        var rounds = 0
        while !held.isEmpty, !Task.isCancelled {
            let waiting = waitedFor()
            runner.onRetrying(waiting.map(\.item.title))
            // Speakers are asked at once (only an old reading spoke against them); the others were just tried.
            var asked = waiting.filter(isSpeaker)
            let hasSpeaker = !asked.isEmpty
            if Date().timeIntervalSince(lastDeviceCheck) >= TimeInterval(patience.deviceSeconds) {
                asked += waiting.filter { !isSpeaker($0) }
                lastDeviceCheck = Date()
            }
            rounds += 1
            let up = asked.isEmpty ? [] : await runner.reachable(asked)
            // The other devices may have changed the Keep on list since the step first went out.
            runner.context.sync?.requestArrived()
            if !up.isEmpty {
                runner.onWait(nil)
                await runHeld(up, since: start)
            }
            let pause = hasSpeaker ? patience.speakerSeconds : patience.deviceSeconds
            guard !held.isEmpty, Date().addingTimeInterval(TimeInterval(pause)) <= deadline else { break }
            runner.onWait(deadline)
            do { try await runner.sleep(pause) } catch { break }
            if patience.isStale(since: start) { break }
        }
        runner.onWait(nil)
        runner.onRetrying([])
        Self.log.notice("scene retry silent=\(self.held.count, privacy: .public) rounds=\(rounds, privacy: .public) took=\(Int(Date().timeIntervalSince(start)), privacy: .public)s")
        giveUpOnHeld()
    }

    /// Each silent item once; two steps may wait for different lights of one group.
    private func waitedFor() -> [SceneSilentItem] {
        var waiting: [SceneSilentItem] = []
        for item in held.flatMap(\.waiting) {
            if let known = waiting.firstIndex(where: { $0.key == item.key }) {
                waiting[known].lights.formUnion(item.lights)
            } else {
                waiting.append(item)
            }
        }
        return waiting
    }

    /// Runs the held steps, in the listed order, on the items in `up`; what stays silent stays held, and so
    /// does everything once the wait that began at `start` is stale (the phone was locked meanwhile).
    private func runHeld(_ up: Set<String>, since start: Date) async {
        var silent = Set(held.flatMap(\.waiting).map(\.key)).subtracting(up)
        // Per group, the lights an earlier step still waits for: a later step must not reach them first.
        var behind: [String: Set<String>] = [:]
        var left: [SceneHeldStep] = []
        for entry in held {
            guard !Task.isCancelled, !runner.patience.isStale(since: start) else { left.append(entry); continue }
            guard !blocked.contains(entry.step.targetKey) else { record(entry.index, entry.step, .failed(.skipped)); continue }
            let tried = await retried(entry, silent: &silent, behind: &behind)
            if tried.waiting.isEmpty { record(tried.index, tried.step, finalStatus(tried)) } else { left.append(tried) }
        }
        held = left
    }

    /// Sends one held step again to those of its items that are back.
    private func retried(_ step: SceneHeldStep, silent: inout Set<String>,
                         behind: inout [String: Set<String>]) async -> SceneHeldStep {
        var entry = step
        let target = toolbox.targets.target(key: entry.step.targetKey)
        var waiting: [SceneSilentItem] = []
        for item in entry.waiting {
            guard !Task.isCancelled, !silent.contains(item.key) else { waiting.append(item); continue }
            let result = await runner.retry(item, action: entry.step.action, sent: entry.sent,
                                            behind: behind[item.key] ?? [], toolbox: toolbox)
            if let still = result.still {
                waiting.append(still)
                behind[item.key, default: []].formUnion(still.lights)
                if !still.restAnswered { silent.insert(item.key) }
            }
            guard let status = result.status else { continue }
            entry.sent = true
            if case .room? = target { continue }
            // A light that joined late does not undo what the rest of its group reported.
            entry.status = entry.status == .unconfirmed && status == .done ? .unconfirmed : status
        }
        entry.waiting = waiting
        return entry
    }

    private func giveUpOnHeld() {
        for entry in held {
            gaveUp.formUnion(entry.waiting.map(\.key))
            let status = finalStatus(entry)
            record(entry.index, entry.step, Task.isCancelled && !status.wasSent ? .failed(.skipped) : status)
        }
        held = []
    }

    /// How a held step ended: a room is read again as a whole, since its items came back one by one.
    private func finalStatus(_ entry: SceneHeldStep) -> SceneStepStatus {
        guard var status = entry.status else { return .failed(.skipped) }
        if case .room(let room)? = toolbox.targets.target(key: entry.step.targetKey), case .power(let on) = entry.step.action {
            status = runner.status(toolbox.roomOutcome(room, on: on), target: .room(room))
        }
        return judged(status, anySilent: !entry.waiting.isEmpty)
    }

    /// A step is not plainly done while something in it never answered: a light with no reading does not count
    /// as on, so a room that was switched off would otherwise read as done.
    private func judged(_ status: SceneStepStatus, anySilent: Bool) -> SceneStepStatus {
        anySilent && status == .done ? .unconfirmed : status
    }

    // MARK: - Kinds of item

    /// Whether the speaker has to answer a read before `action` is sent. Its last reading decides only
    /// while fresh; a speaker that is to be switched off is never waited for.
    private func needsWait(_ id: String, for action: MobileSceneAction) -> Bool {
        if case .power(false) = action { return false }
        let speakers = runner.context.speakers
        return speakers.isOn(id) == nil || speakers.freshness(id) != .fresh
    }

    private func isSpeaker(_ silent: SceneSilentItem) -> Bool {
        if case .speaker = silent.item { return true }
        return false
    }

    private func isDevice(_ target: HomeTarget?) -> Bool {
        if case .item(.device)? = target { return true }
        return false
    }
}
