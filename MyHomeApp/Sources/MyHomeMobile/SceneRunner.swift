import BriturnCloud
import Foundation
import HomeReach
import KEFControl
import os
import TuyaCloud

/// Runs a scene's steps one after another, in the listed order; only the steps
/// of an item that does not answer yet are held until it does. Never in
/// parallel: Briturn keeps only the newest queued adjustment and a power
/// command is refused while one is in flight. Every step goes through the
/// same toolbox paths as the agent's tools. A step that definitely failed
/// (offline, not found, cannot do it, refused) skips the later steps on the
/// same target; one with an unknown outcome does not. A wait step sleeps and
/// carries on; it is never a failure. Cancelling the task stops the run: a
/// wait in progress ends at once and every later step is skipped.
@MainActor
struct SceneRunner {
    let context: HomeContext
    /// How a wait passes; throws when cancelled. Replaceable so tests need not really wait.
    var sleep: (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    /// Told when a wait starts (with the time it ends) and when it is over (nil).
    var onWait: (Date?) -> Void = { _ in }
    /// Told as each step starts, with its 1-based position in the scene.
    var onStep: (Int) -> Void = { _ in }

    /// Told the names of the items being waited for; empty when that is over.
    var onRetrying: ([String]) -> Void = { _ in }

    /// How long an item that does not answer yet is waited for.
    var patience = SceneRetry.fromDefaults()
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "scenes")

    func run(_ scene: MobileScene) async -> SceneRunResult {
        let toolbox = HomeToolbox(context: context)
        let options = SceneOptions(context: context)
        var blocked = Set<String>()
        var outcomes: [Int: SceneStepOutcome] = [:]
        var stopped = false
        // Steps of items that do not answer yet: the other steps go first, these follow once the item is up.
        var held: [SceneHeldStep] = []
        // Light steps that went out and whose lights have yet to say whether they took it.
        var sent: [SceneSentStep] = []
        // Items waited for in vain: they are not waited for twice in one run.
        var gaveUp = Set<String>()

        func record(_ index: Int, _ step: MobileSceneStep, _ status: SceneStepStatus) {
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

        /// Runs the held steps, in the listed order, on the items in `up`; what stays silent stays held, and so
        /// does everything once the wait that began at `start` is stale (the phone was locked meanwhile).
        func runHeld(_ up: Set<String>, since start: Date) async {
            var silent = Set(held.flatMap(\.waiting).map(\.key)).subtracting(up)
            var left: [SceneHeldStep] = []
            for var entry in held {
                guard !Task.isCancelled, !patience.isStale(since: start) else { left.append(entry); continue }
                guard !blocked.contains(entry.step.targetKey) else { record(entry.index, entry.step, .failed(.skipped)); continue }
                let target = toolbox.targets.target(key: entry.step.targetKey)
                var waiting: [SceneSilentItem] = []
                for item in entry.waiting {
                    guard !Task.isCancelled, !silent.contains(item.key) else { waiting.append(item); continue }
                    let result = await retry(item, action: entry.step.action, sent: entry.sent, toolbox: toolbox)
                    if let still = result.still {
                        waiting.append(still)
                        if !still.restAnswered { silent.insert(item.key) }
                    }
                    guard let status = result.status else { continue }
                    entry.sent = true
                    if case .room? = target { continue }
                    // A light that joined late does not undo what the rest of its group reported.
                    entry.status = entry.status == .unconfirmed && status == .done ? .unconfirmed : status
                }
                entry.waiting = waiting
                guard waiting.isEmpty else { left.append(entry); continue }
                record(entry.index, entry.step, finalStatus(entry))
            }
            held = left
        }

        /// How a held step ended: a room is read again as a whole, since its items came back one by one, and a
        /// light group with a light that never answered is not plainly done.
        func finalStatus(_ entry: SceneHeldStep) -> SceneStepStatus {
            guard let status = entry.status else { return .failed(.skipped) }
            if case .room(let room)? = toolbox.targets.target(key: entry.step.targetKey), case .power(let on) = entry.step.action {
                return self.status(toolbox.roomOutcome(room, on: on, kept: status.keptNames), target: .room(room))
            }
            return status == .done && !entry.waiting.isEmpty ? .unconfirmed : status
        }

        /// Asks the silent items again and again, in one window for all of them, and runs their steps as they come
        /// up. Then each step keeps how it last ended, and steps that were never tried are skipped.
        func finishHeld() async {
            guard !held.isEmpty else { return }
            let start = Date()
            let deadline = patience.deadline(from: start)
            var lastDeviceCheck = start
            var rounds = 0
            while !held.isEmpty, !Task.isCancelled {
                // Each item once; two steps may wait for different lights of one group.
                var waiting: [SceneSilentItem] = []
                for item in held.flatMap(\.waiting) {
                    if let known = waiting.firstIndex(where: { $0.key == item.key }) {
                        waiting[known].lights.formUnion(item.lights)
                    } else {
                        waiting.append(item)
                    }
                }
                onRetrying(waiting.map(\.item.title))
                // Speakers are asked at once (only an old reading spoke against them); the others were just tried.
                var asked = waiting.filter(isSpeaker)
                let hasSpeaker = !asked.isEmpty
                if Date().timeIntervalSince(lastDeviceCheck) >= TimeInterval(patience.deviceSeconds) {
                    asked += waiting.filter { !isSpeaker($0) }
                    lastDeviceCheck = Date()
                }
                rounds += 1
                let up = asked.isEmpty ? [] : await reachable(asked)
                if !up.isEmpty {
                    onWait(nil)
                    await runHeld(up, since: start)
                }
                let pause = hasSpeaker ? patience.speakerSeconds : patience.deviceSeconds
                guard !held.isEmpty, Date().addingTimeInterval(TimeInterval(pause)) <= deadline else { break }
                onWait(deadline)
                do { try await sleep(pause) } catch { break }
                if patience.isStale(since: start) { break }
            }
            onWait(nil)
            onRetrying([])
            Self.log.notice("scene retry silent=\(held.count, privacy: .public) rounds=\(rounds, privacy: .public) took=\(Int(Date().timeIntervalSince(start)), privacy: .public)s")
            for entry in held {
                gaveUp.formUnion(entry.waiting.map(\.key))
                let status = finalStatus(entry)
                record(entry.index, entry.step, Task.isCancelled && !status.wasSent ? .failed(.skipped) : status)
            }
            held = []
        }

        /// Records how a step that went out ended, or holds it when its item is silent.
        func conclude(_ step: SceneSentStep) async {
            let ended = await settled(step, toolbox: toolbox)
            let silent = Task.isCancelled ? [] : ended.silent.filter { !gaveUp.contains($0.key) }
            if silent.isEmpty {
                record(step.index, step.step, ended.status)
            } else {
                held.append(SceneHeldStep(index: step.index, step: step.step, waiting: silent, status: ended.status, sent: true))
            }
        }

        func collectAnswers() async {
            let steps = sent
            sent = []
            for step in steps { await conclude(step) }
        }

        /// Runs one step now, or skips it, or holds it behind an item that is already waited for.
        func perform(_ index: Int, _ step: MobileSceneStep, on target: HomeTarget?) async {
            guard !Task.isCancelled, !blocked.contains(step.targetKey) else { return record(index, step, .failed(.skipped)) }
            // The item is already waited for: this step keeps its place behind that.
            if let earlier = held.flatMap(\.waiting).first(where: { $0.key == step.targetKey && !$0.restAnswered }) {
                held.append(SceneHeldStep(index: index, step: step, waiting: [earlier]))
                return
            }
            if !gaveUp.contains(step.targetKey), let speakerId = options.speakerId(target), case .item(let item)? = target,
               needsWait(speakerId, for: step.action) {
                held.append(SceneHeldStep(index: index, step: step, waiting: [SceneSilentItem(item: item)], status: .failed(.offline)))
                return
            }
            let started = Date()
            let status = await execute(step.action, on: target, toolbox: toolbox)
            let out = SceneSentStep(index: index, step: step, target: target, status: status, started: started)
            if answersLater(target) { sent.append(out) } else { await conclude(out) }
        }

        for (index, step) in scene.steps.enumerated() {
            onStep(index + 1)
            let target = toolbox.targets.target(key: step.targetKey)
            if needsAnswers(of: sent, before: step, on: target) { await collectAnswers() }
            if case .wait(let requested) = step.action {
                await finishHeld()
                let outcome = await wait(step, requested: requested, options: options)
                if outcome.status == .stopped { stopped = true }
                outcomes[index] = outcome
                continue
            }
            // A room step keeps its place after the held steps of the items in it.
            if case .room(let room)? = target {
                let members = Set(room.items.map(\.key))
                if held.flatMap(\.waiting).contains(where: { members.contains($0.key) }) { await finishHeld() }
            }
            if Task.isCancelled { stopped = true }
            await perform(index, step, on: target)
        }
        if !sent.isEmpty || !held.isEmpty {
            await collectAnswers()
            await finishHeld()
            if Task.isCancelled { stopped = true }
        }
        let ordered = outcomes.sorted { $0.key < $1.key }.map(\.value)
        return SceneRunResult(sceneName: scene.displayName, outcomes: ordered, wasStopped: stopped)
    }

    /// Whether the speaker has to answer a read before `action` is sent. Its last reading decides only
    /// while fresh; a speaker that is to be switched off is never waited for.
    private func needsWait(_ id: String, for action: MobileSceneAction) -> Bool {
        if case .power(false) = action { return false }
        return context.speakers.isOn(id) == nil || context.speakers.freshness(id) != .fresh
    }

    private func isSpeaker(_ silent: SceneSilentItem) -> Bool {
        if case .speaker = silent.item { return true }
        return false
    }

    private func isDevice(_ target: HomeTarget?) -> Bool {
        if case .item(.device)? = target { return true }
        return false
    }

    /// Sleeps the step's length (held to the configured maximum). It never blocks a target.
    private func wait(_ step: MobileSceneStep, requested: Int, options: SceneOptions) async -> SceneStepOutcome {
        func outcome(_ seconds: Int, _ status: SceneStepStatus) -> SceneStepOutcome {
            SceneStepOutcome(stepId: step.id, targetKey: step.targetKey, targetName: String(localized: "scene.wait.title"),
                             summary: options.summary(of: .wait(seconds: seconds), target: nil), status: status, isWait: true)
        }
        // Without the settings section there is no maximum to hold the wait to, so it is not guessed.
        guard let settings = options.sceneSettings else { return outcome(requested, .failed(.cannotDo)) }
        let seconds = settings.clampedWait(requested)
        if Task.isCancelled { return outcome(seconds, .stopped) }
        onWait(Date().addingTimeInterval(TimeInterval(seconds)))
        defer { onWait(nil) }
        do {
            try await sleep(seconds)
            return outcome(seconds, .done)
        } catch {
            return outcome(seconds, .stopped)
        }
    }

    func execute(_ action: MobileSceneAction, on target: HomeTarget?, toolbox: HomeToolbox) async -> SceneStepStatus {
        guard let target = target else { return .failed(.notFound) }
        // Lights that can be switched but not reached now are offline, not unable.
        if let group = SceneOptions(context: context).lightGroup(target), group.controllable.isEmpty, group.rows.contains(where: \.canSwitch) {
            return .failed(.offline)
        }
        switch action {
        case .power(let on): return status(await toolbox.setPower(target, on: on), target: target)
        case .datapoint(let dpId, let value): return await write(dpId, value, to: target, toolbox: toolbox)
        case .light(let look): return await adjust(look, target: target, toolbox: toolbox)
        case .input(let input): return await write(.input(KEFInput(wireValue: input)), to: target)
        case .volume(let level): return await write(.volume(level), to: target)
        case .mute(let muted): return await write(.mute(muted), to: target)
        case .wait, .unsupported: return .failed(.cannotDo)
        }
    }

    /// One speaker command, through the speaker model's own write and read-back.
    private func write(_ action: KEFAction, to target: HomeTarget) async -> SceneStepStatus {
        guard let id = SceneOptions(context: context).speakerId(target) else { return .failed(.cannotDo) }
        switch await context.speakers.write(id, action) {
        case .confirmed, .superseded: return .done
        case .mismatch, .unconfirmed: return .unconfirmed
        case .failed(let error):
            switch error {
            case .standbyBlocksWrite: return .failed(.standby)
            case .volumeOutOfRange, .unsupportedInput, .unsupportedModel: return .failed(.cannotDo)
            case .rejected, .authenticationRequired: return .failed(.refused)
            case .invalidAddress, .timeout, .unreachable, .malformedResponse:
                return .failed(context.speakers.hasFailed(id) ? .offline : .noResponse)
            }
        }
    }

    func status(_ outcome: HomeToolbox.PowerOutcome, target: HomeTarget) -> SceneStepStatus {
        switch outcome {
        case .done: return .done
        // Some of a room moved: sent, not confirmed.
        case .partial: return .unconfirmed
        // Reported, never silent: the Keep-on names show in the run's spoken and detail text.
        case .refusedKeepOn: return .keptOn(names: [target.name], sent: false)
        case .doneKeeping(let names): return .keptOn(names: names, sent: true)
        case .failed(let reason):
            switch reason {
            case "offline": return .failed(.offline)
            case "no_power_control": return .failed(.cannotDo)
            case "busy": return .failed(.busy)
            // A write that went out but was not confirmed is "sent, not confirmed"; nothing reaching a
            // Tuya device on any path is "no response".
            case "not_confirmed": return sendFailed(target) ? .failed(.noResponse) : .unconfirmed
            default: return .failed(.noResponse)
            }
        }
    }

    /// Whether the target's model recorded a real send error (a publish that threw), as
    /// opposed to a write that went out but was not read back. A room cannot tell.
    private func sendFailed(_ target: HomeTarget) -> Bool {
        switch target {
        // A Tuya device says how its write ended itself (`tapResult`): "not_confirmed" is already the unconfirmed case.
        case .item(.device): return false
        case .item(.lights): return context.briturn.errorCode != nil
        case .item, .room: return false
        }
    }

    private func write(_ dpId: String, _ value: TuyaJSON, to target: HomeTarget, toolbox: HomeToolbox) async -> SceneStepStatus {
        guard case .item(.device(let row)) = target, let model = context.deviceModel(row) else { return .failed(.cannotDo) }
        // Not refused for being offline: the write tries every path and the outcome says how it ended.
        // The datapoint must still be a writable control of the device, and the value must still fit it.
        guard let control = model.settableDatapoints.first(where: { $0.dpId == dpId && $0.kind != .text }),
              Self.fits(value, control) else { return .failed(.cannotDo) }
        switch await toolbox.writeDatapoint(model, dpId: dpId, value: value) {
        case .busy: return .failed(.busy)
        case .keptOn: return .keptOn(names: [target.name], sent: false)
        case .confirmed: return .done
        case .noResponse: return .failed(.noResponse)
        case .unconfirmed(let code):
            return code == nil || code == DeviceModel.notConfirmedCode ? .unconfirmed : .failed(.noResponse)
        }
    }

    private static func fits(_ value: TuyaJSON, _ control: DatapointControl) -> Bool {
        switch control.kind {
        case .boolean: return value.boolValue != nil
        case .choice(let options): return value.stringValue.map(options.contains) ?? false
        case .number(let range): return value.numberValue.map { $0 >= Double(range.min) && $0 <= Double(range.max) } ?? false
        case .text, .autoOff: return false
        }
    }

    private func adjust(_ look: LightLook, target: HomeTarget, toolbox: HomeToolbox) async -> SceneStepStatus {
        guard let group = SceneOptions(context: context).lightGroup(target) else { return .failed(.cannotDo) }
        guard !group.controllable.isEmpty else { return .failed(.offline) }
        let outcome = await toolbox.applyLight(look.request, to: [group])
        if outcome.supported == 0 { return .failed(.cannotDo) }
        if outcome.applied == outcome.supported { return .done }
        if outcome.applied > 0 { return .unconfirmed }
        guard let code = outcome.errorCode else { return .failed(.busy) }
        let unheard: [BriturnCloudError] = [.deviceOffline, .network, .commandUnconfirmed]
        return unheard.contains { BriturnModel.code($0) == code } ? .failed(.noResponse) : .failed(.refused)
    }
}

/// The single gate every scene run goes through (Scenes tab, editor, Home
/// strip, Siri): two overlapping runs would break the serial order the
/// runner relies on, so a second request while one is running is refused.
@MainActor
final class SceneRunModel: ObservableObject {
    @Published private(set) var runningId: UUID?
    /// The latest finished run, kept until the next one.
    @Published private(set) var result: SceneRunResult?
    /// The scene `result` belongs to.
    @Published private(set) var resultSceneId: UUID?
    /// When the wait step now in progress ends; nil while no wait is running.
    @Published private(set) var waitEndsAt: Date?
    /// The 1-based position of the step now running; nil while no scene runs.
    @Published private(set) var runningStep: Int?
    /// The items the run now waits for because they do not answer yet.
    private var retrying: [String] = []
    private let context: HomeContext
    /// The run in progress, kept so Stop can cancel it.
    private var runTask: Task<SceneRunResult, Never>?

    init(context: HomeContext) {
        self.context = context
    }

    var isRunning: Bool { runningId != nil }

    /// Runs `scene` and returns its result; nil when another run is still going.
    /// Cancelling the caller (or `stop()`) ends a wait in progress and skips the rest.
    @discardableResult
    func run(_ scene: MobileScene) async -> SceneRunResult? {
        guard runningId == nil else { return nil }
        runningId = scene.id
        result = nil
        // The phone may be locked right after the tap: the scene goes on for as long as iOS allows, then stops.
        let background = BackgroundTime { [weak self] in self?.stop() }
        defer { background.end() }
        var runner = SceneRunner(context: context)
        runner.onWait = { [weak self] endsAt in self?.waitEndsAt = endsAt }
        runner.onStep = { [weak self] step in self?.runningStep = step }
        runner.onRetrying = { [weak self] names in self?.retrying = names }
        let task = Task { await runner.run(scene) }
        runTask = task
        let outcome = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        result = outcome
        resultSceneId = scene.id
        waitEndsAt = nil
        runningStep = nil
        runTask = nil
        runningId = nil
        return outcome
    }

    /// Runs `scene` for Siri and returns what to say, at `answerBy` at the latest: the system ends an intent that
    /// takes longer. A run still going then (a wait, an item that does not answer yet) says so and goes on for as long
    /// as the system lets the app run in the background; the Scenes tab shows how it ended. Nil when another run is going.
    func runForSiri(_ scene: MobileScene, answerBy: Date) async -> String? {
        guard runningId == nil else { return nil }
        // Cancelling Siri before it answered stops the scene, as it does for a run started in the app.
        return await withTaskCancellationHandler {
            await answerForSiri(scene, answerBy: answerBy)
        } onCancel: {
            Task { @MainActor in self.stop() }
        }
    }

    private func answerForSiri(_ scene: MobileScene, answerBy: Date) async -> String? {
        await withCheckedContinuation { continuation in
            var waitingForAnswer = true
            func answer(_ text: String?) {
                guard waitingForAnswer else { return }
                waitingForAnswer = false
                continuation.resume(returning: text)
            }
            Task {
                let result = await run(scene)
                answer(result?.spokenText)
            }
            Task {
                try? await Task.sleep(for: .seconds(max(answerBy.timeIntervalSinceNow, 0)))
                answer(retrying.isEmpty ? String(localized: "scene.spoken.running \(scene.displayName)")
                    : String(localized: "scene.spoken.retrying \(scene.displayName) \(ListFormatter.localizedString(byJoining: retrying))"))
            }
        }
    }

    /// Stops the run in progress: a wait ends at once and the remaining steps are skipped.
    func stop() {
        runTask?.cancel()
    }

    /// Fire-and-forget form for buttons.
    func start(_ scene: MobileScene) {
        Task { await run(scene) }
    }
}
