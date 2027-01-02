import BriturnCloud
import Foundation
import HomeReach
import KEFControl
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

    func run(_ scene: MobileScene) async -> SceneRunResult {
        await SceneRun(scene, by: self).run()
    }

    /// Sleeps the step's length (held to the configured maximum). It never blocks a target.
    func wait(_ step: MobileSceneStep, requested: Int, options: SceneOptions) async -> SceneStepOutcome {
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
            case HomeToolbox.stopped: return .stopped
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
        case .stopped: return .stopped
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
        guard let outcome = await toolbox.applyLight(look.request, to: [group]) else { return .stopped }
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
        context.sync?.requestArrived()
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
