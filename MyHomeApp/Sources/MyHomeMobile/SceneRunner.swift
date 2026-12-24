import Foundation
import KEFControl
import os
import TuyaCloud

/// Runs a scene's steps one after another, in the listed order; only the steps
/// of a speaker that is still starting up are held until it answers. Never in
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

    /// How long a speaker that is still starting up is waited for.
    var wake = SpeakerWake.fromDefaults()
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "scenes")

    func run(_ scene: MobileScene) async -> SceneRunResult {
        let toolbox = HomeToolbox(context: context)
        let options = SceneOptions(context: context)
        var blocked = Set<String>()
        var outcomes: [Int: SceneStepOutcome] = [:]
        var stopped = false
        // Steps of speakers that do not answer yet: the other steps go first, these follow once the speaker is up.
        var held: [(index: Int, step: MobileSceneStep, speakerId: String)] = []

        /// Runs one step now, or skips it; `offline` when its speaker was waited for and never answered.
        func finish(_ index: Int, _ step: MobileSceneStep, offline: Bool = false) async {
            let target = toolbox.targets.target(key: step.targetKey)
            let status: SceneStepStatus
            if blocked.contains(step.targetKey) || Task.isCancelled {
                status = .failed(.skipped)
            } else {
                status = offline ? .failed(.offline) : await execute(step.action, on: target, toolbox: toolbox)
                // A Tuya device that answered on no path after every path was tried is a definite failure too:
                // its later steps are skipped instead of each waiting out a full tap.
                if case .failed(let failure) = status, failure.blocksTarget || (failure == .noResponse && isDevice(target)) {
                    blocked.insert(step.targetKey)
                }
            }
            outcomes[index] = SceneStepOutcome(
                stepId: step.id, targetKey: step.targetKey,
                targetName: target?.name ?? String(localized: "scene.missingDevice"),
                summary: options.summary(of: step.action, target: target), status: status)
        }

        /// Waits for the held speakers (one window for all of them) and runs their steps in the listed order.
        func finishHeld() async {
            guard !held.isEmpty else { return }
            let waiting = held
            held = []
            let start = Date()
            var answered: [String: Bool] = [:]
            for item in waiting where answered[item.speakerId] == nil {
                answered[item.speakerId] = await waitForSpeaker(item.speakerId, since: start)
            }
            for item in waiting {
                await finish(item.index, item.step, offline: answered[item.speakerId] != true)
            }
        }

        for (index, step) in scene.steps.enumerated() {
            onStep(index + 1)
            if case .wait(let requested) = step.action {
                await finishHeld()
                let outcome = await wait(step, requested: requested, options: options)
                if outcome.status == .stopped { stopped = true }
                outcomes[index] = outcome
                continue
            }
            let target = toolbox.targets.target(key: step.targetKey)
            // A room may hold the same speaker, so its step keeps its place after the held ones.
            if case .room? = target { await finishHeld() }
            if Task.isCancelled { stopped = true }
            if !Task.isCancelled, !blocked.contains(step.targetKey), let speakerId = options.speakerId(target),
               held.contains(where: { $0.speakerId == speakerId }) || needsWait(speakerId, for: step.action) {
                held.append((index, step, speakerId))
                continue
            }
            await finish(index, step)
        }
        if !held.isEmpty {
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

    /// Reads the speaker until it answers. The countdown shows only once a first read has failed.
    private func waitForSpeaker(_ id: String, since start: Date) async -> Bool {
        let speakers = context.speakers
        var tries = 0
        defer { onWait(nil) }
        let answered = await wake.untilAnswering(since: start, sleep: { seconds in
            onWait(wake.deadline(from: start))
            try await sleep(seconds)
        }, answers: {
            tries += 1
            return await speakers.answersNow(id)
        })
        Self.log.notice("scene speaker wait answered=\(answered, privacy: .public) tries=\(tries, privacy: .public) took=\(Int(Date().timeIntervalSince(start)), privacy: .public)s")
        return answered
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

    private func execute(_ action: MobileSceneAction, on target: HomeTarget?, toolbox: HomeToolbox) async -> SceneStepStatus {
        guard let target = target else { return .failed(.notFound) }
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

    private func status(_ outcome: HomeToolbox.PowerOutcome, target: HomeTarget) -> SceneStepStatus {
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
        case .text: return false
        }
    }

    private func adjust(_ look: LightLook, target: HomeTarget, toolbox: HomeToolbox) async -> SceneStepStatus {
        guard let group = SceneOptions(context: context).lightGroup(target) else { return .failed(.cannotDo) }
        guard !group.controllable.isEmpty else { return .failed(.offline) }
        let outcome = await toolbox.applyLight(look.request, to: [group])
        if outcome.supported == 0 { return .failed(.cannotDo) }
        if outcome.applied == outcome.supported { return .done }
        if outcome.applied > 0 { return .unconfirmed }
        return outcome.errorCode == nil ? .failed(.busy) : .failed(.refused)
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
        var runner = SceneRunner(context: context)
        runner.onWait = { [weak self] endsAt in self?.waitEndsAt = endsAt }
        runner.onStep = { [weak self] step in self?.runningStep = step }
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

    /// Stops the run in progress: a wait ends at once and the remaining steps are skipped.
    func stop() {
        runTask?.cancel()
    }

    /// Fire-and-forget form for buttons.
    func start(_ scene: MobileScene) {
        Task { await run(scene) }
    }
}
