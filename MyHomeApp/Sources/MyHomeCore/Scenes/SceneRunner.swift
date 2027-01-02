// baseline-guard:allow new source file, no prior baseline
// Runs a scene: steps for the SAME device run one after another in listed
// order (speaker on BEFORE its input); different devices run concurrently,
// capped by ControlConfig.parallelDevices. Every step goes through
// DeviceController.perform with confirmed = true (the user built the scene,
// so there is no "Go ahead?"). If a step definitely failed (refused, offline,
// unsupported), the rest of that device's steps are skipped; an unknown
// transport outcome still lets the next step try. Only positive evidence counts as done; a write sent
// without a read-back is "unconfirmed", not a failure.
import Foundation
import HomeSync

/// Why a step was not sent.
public enum SceneFailure: Equatable, Sendable {
    case noResponse, refused, offline, unreachable, cannotDo, notFound
    /// An earlier step on the same device failed, or the run was cancelled.
    case skipped

    /// Spoken after the device name: "Master fan didn't respond".
    public var phrase: String {
        switch self {
        case .noResponse: return "didn't respond"
        case .refused: return "refused"
        case .offline: return "is offline"
        case .unreachable: return "can't be reached"
        case .cannotDo: return "can't do that"
        case .notFound: return "wasn't found"
        case .skipped: return "was skipped"
        }
    }
}

/// Pauses a scene for a whole number of seconds (a "Wait" step).
public typealias SceneSleeper = @Sendable (Int) async -> Void

public enum SceneStepStatus: Equatable, Sendable {
    case done
    /// Sent, nothing from the device confirms it yet.
    case unconfirmed
    case failed(SceneFailure)

    public var wasSent: Bool {
        switch self {
        case .done, .unconfirmed: return true
        case .failed: return false
        }
    }
}

/// What an executor reports for one step.
public struct SceneStepReport: Equatable, Sendable {
    public var status: SceneStepStatus
    public var deviceName: String?
    /// The controller's own sentence ("Couldn't turn on Fan: bad id.") for the HUD.
    public var detail: String
    /// The devices nothing was heard from and that are worth asking again (several for a light group).
    /// Empty when the step is over, however it ended.
    public var unanswered: [String] = []
    /// Some of the step's devices did answer: only the silent ones are retried, and the target's next steps go on.
    public var partlyAnswered = false
    /// A write went out to a silent device, so it may have landed: the device is read before it is sent again.
    public var attempted = false
    /// How the step ended on the devices that did answer.
    public var settled = SceneStepStatus.done

    public init(status: SceneStepStatus, deviceName: String? = nil, detail: String = "") {
        self.status = status
        self.deviceName = deviceName
        self.detail = detail
    }
}

/// The seam between the runner and the control layer (DeviceController in the app).
@MainActor
public protocol SceneStepExecuting: AnyObject {
    func executeSceneStep(_ command: DeviceCommand, deviceId: String, origin: CommandOrigin) async -> SceneStepReport
    func sceneDeviceName(_ deviceId: String) -> String?
    var sceneParallelDevices: Int { get }
    /// False when `command` should wait for the device to come online first (a speaker still starting up).
    func sceneDeviceAnswers(_ deviceId: String, for command: DeviceCommand) async -> Bool
    /// Checks the silent `members` again, sending nothing, until at least one can be reached. Resolves to the ones
    /// that can; empty when none could within `sceneRetrySeconds` of `start` or the run was stopped.
    func waitForSceneDevices(_ members: [String], since start: Date, sleeper: @escaping SceneSleeper) async -> [String]
    /// Runs a step again on the devices of `previous.unanswered` that are `reachable` now. The report covers the whole step.
    func retrySceneStep(_ command: DeviceCommand, deviceId: String, after previous: SceneStepReport, reachable: [String],
                        origin: CommandOrigin) async -> SceneStepReport
    var sceneRetrySeconds: Int { get }
}

/// Nothing to wait for unless the executor says so.
public extension SceneStepExecuting {
    func sceneDeviceAnswers(_ deviceId: String, for command: DeviceCommand) async -> Bool { true }
    func waitForSceneDevices(_ members: [String], since start: Date, sleeper: @escaping SceneSleeper) async -> [String] { [] }
    func retrySceneStep(_ command: DeviceCommand, deviceId: String, after previous: SceneStepReport, reachable: [String],
                        origin: CommandOrigin) async -> SceneStepReport {
        await executeSceneStep(command, deviceId: deviceId, origin: origin)
    }
    var sceneRetrySeconds: Int { 0 }
}

public struct SceneStepOutcome: Identifiable, Equatable, Sendable {
    public let stepId: UUID
    public let deviceId: String
    public let deviceName: String
    public let action: SceneAction
    public let status: SceneStepStatus
    public let detail: String
    public var id: UUID { stepId }
}

public struct SceneRunResult: Equatable, Sendable {
    public let sceneName: String
    /// One per step, in the scene's step order.
    public let outcomes: [SceneStepOutcome]

    public var sentCount: Int { outcomes.filter { $0.status.wasSent }.count }
    public var anySent: Bool { sentCount > 0 }
    public var allSent: Bool { !outcomes.isEmpty && sentCount == outcomes.count }
    public var allConfirmed: Bool { !outcomes.isEmpty && outcomes.allSatisfy { $0.status == .done } }

    /// Devices with a failed step, once each, in step order, with the first failure's reason.
    var failures: [(name: String, failure: SceneFailure)] {
        var seen = Set<String>()
        var list: [(String, SceneFailure)] = []
        for outcome in outcomes {
            guard case .failed(let failure) = outcome.status, seen.insert(outcome.deviceId).inserted else { continue }
            list.append((outcome.deviceName, failure))
        }
        return list
    }

    /// "Fan didn't respond and Study lamp is offline" for the ones of `names` that failed; nil when none did.
    func stillFailedText(of names: [String]) -> String? {
        let failed = failures.filter { names.contains($0.name) }
        return failed.isEmpty ? nil : CommandPhrasing.list(failed.map { "\($0.name) \($0.failure.phrase)" }, conjunction: "and")
    }

    /// The short outcome only (voice): "Study done" / "Good night done, Master fan didn't respond".
    /// "done" rather than "on": a scene such as Good night mostly switches things off.
    public var spokenText: String {
        if outcomes.isEmpty { return "\(sceneName) has no steps" }
        let problems = CommandPhrasing.list(failures.map { "\($0.name) \($0.failure.phrase)" }, conjunction: "and")
        if allSent { return "\(sceneName) done" }
        return anySent ? "\(sceneName) done, \(problems)" : "\(sceneName) didn't run, \(problems)"
    }

    /// The full per-step account (HUD, buttons).
    public var detailText: String {
        if outcomes.isEmpty { return "\(sceneName) has no steps." }
        var lines = ["\(sceneName): \(sentCount) of \(outcomes.count) steps sent."]
        for outcome in outcomes {
            let state: String
            switch outcome.status {
            case .done: state = "done"
            case .unconfirmed: state = "sent, not confirmed yet"
            case .failed(let failure): state = outcome.detail.isEmpty ? failure.phrase : outcome.detail
            }
            lines.append("\(outcome.deviceName): \(outcome.action.summary) — \(state)")
        }
        return lines.joined(separator: "\n")
    }
}

@MainActor
public struct SceneRunner {
    private let executor: SceneStepExecuting
    private let sleeper: SceneSleeper

    /// `sleeper` pauses a scene's "Wait" steps (whole seconds); tests inject one that does not really wait.
    public init(executor: SceneStepExecuting, sleeper: @escaping SceneSleeper = SceneRunner.systemSleeper) {
        self.executor = executor
        self.sleeper = sleeper
    }

    public init(controller: DeviceController, sleeper: @escaping SceneSleeper = SceneRunner.systemSleeper) {
        self.executor = controller
        self.sleeper = sleeper
    }

    /// Returns early when the task is cancelled; the runner checks for that after it.
    public nonisolated static let systemSleeper: SceneSleeper = { seconds in
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// The whole scene, waits included: returns once the last stage is done.
    /// Cancelling the caller cancels the run (every remaining step is skipped).
    public func run(_ scene: HomeScene, origin: CommandOrigin) async -> SceneRunResult {
        let started = await start(scene, origin: origin)
        guard let rest = started.rest else { return started.first }
        return await withTaskCancellationHandler { await rest.value } onCancel: { rest.cancel() }
    }

    /// Runs the first stage (everything before the first wait) and returns.
    /// A scene with a wait, or with a device that does not answer yet,
    /// continues in `rest`, which resolves to the WHOLE
    /// run's result; cancel it to skip what is left. `onWait` hears each wait
    /// begin (its seconds) and end (nil).
    public func start(_ scene: HomeScene, origin: CommandOrigin,
                      onWait: (@MainActor (Int?) -> Void)? = nil) async -> SceneRunStart {
        let run = SceneStagedRun(scene: scene, executor: executor, sleeper: sleeper, origin: origin, onWait: onWait)
        await run.runStage(0)
        // Cancelled during the first stage: nothing later may start.
        if !run.hasMore || Task.isCancelled {
            run.skipRemaining(from: 1)
            return SceneRunStart(first: run.result(), rest: nil)
        }
        let first = run.result()
        let retrying = run.heldNames
        let rest = Task { @MainActor in await run.runRest() }
        return SceneRunStart(first: first, rest: rest, retrying: retrying)
    }

    // allow-hardcode: spoken UI copy for a step whose device is no longer in the registry.
    static let unknownDeviceName = "A device"
}

/// What `SceneRunner.start` hands back.
public struct SceneRunStart: Sendable {
    /// The first stage's outcomes (the whole run when `rest` is nil).
    public let first: SceneRunResult
    /// The remaining stages and retries, nil when the first stage was all.
    public let rest: Task<SceneRunResult, Never>?
    /// Names of the devices that did not answer yet and are being retried in `rest`; their steps are not in `first`.
    public var retrying: [String] = []

    public var continues: Bool { rest != nil }

    /// Something went out, or the scene is still to start (it begins with a wait, or its devices do not answer yet).
    public var anySent: Bool { first.anySent || (continues && (first.outcomes.isEmpty || !retrying.isEmpty)) }

    /// The first stage's spoken outcome, plus that the scene goes on.
    public var spokenText: String { Self.spokenText(first, continues: continues, retrying: retrying) }

    public static func spokenText(_ first: SceneRunResult, continues: Bool, retrying: [String] = []) -> String {
        guard continues else { return first.spokenText }
        // allow-hardcode: spoken UI copy.
        let next = retryingText(retrying) ?? (first.outcomes.isEmpty ? "waiting" : "continues after a wait")
        return (first.outcomes.isEmpty ? "\(first.sceneName) started" : first.spokenText) + ", " + next
    }

    /// "still trying Fan and Study lamp"; nil when nothing is being retried.
    static func retryingText(_ names: [String]) -> String? {
        // allow-hardcode: spoken UI copy.
        names.isEmpty ? nil : "still trying " + CommandPhrasing.list(names, conjunction: "and")
    }

    /// The first stage's per-step account, plus the continuation note.
    public var detailText: String {
        guard continues else { return first.detailText }
        // allow-hardcode: wording shown on screen and to the model.
        let note = retrying.isEmpty
            ? "The rest of \(first.sceneName) runs after its wait; those steps are not done yet."
            : "No answer yet from \(CommandPhrasing.list(retrying, conjunction: "and")); still trying. Those steps, and any after them, are not done yet."
        return first.outcomes.isEmpty ? note : first.detailText + "\n" + note
    }
}

// MARK: - DeviceController as the executor

extension DeviceController: SceneStepExecuting {
    public var sceneParallelDevices: Int { config.parallelDevices }

    public func sceneDeviceName(_ deviceId: String) -> String? {
        if let group = SceneStep.groupName(of: deviceId) {
            let members = briturnMembers(ofGroup: group)
            return members.isEmpty ? nil : Self.groupLabel(members.first?.group ?? group, count: members.count)
        }
        // A room the iPhone or iPad named: its own name is all the Mac knows of it.
        if let room = SharedSceneCoding.foreignRoomName(deviceId) { return room }
        return device(id: deviceId)?.name
    }

    /// A group target runs every member in one request, which the resolver
    /// classifies as the Briturn group (one group write, not one per light).
    public func executeSceneStep(_ command: DeviceCommand, deviceId: String, origin: CommandOrigin) async -> SceneStepReport {
        guard !SharedSceneCoding.isForeign(deviceId) else {
            return SceneStepReport(status: .failed(.cannotDo), deviceName: sceneDeviceName(deviceId), detail: SceneAction.keptText)
        }
        let ids = SceneStep.groupName(of: deviceId).map { briturnMembers(ofGroup: $0).map(\.id) } ?? [deviceId]
        guard !ids.isEmpty else { return SceneStepReport(status: .failed(.notFound)) }
        return await runSceneStep(command, on: ids, deviceId: deviceId, origin: origin)
    }

    /// One step on `ids` (a device, or the members of the group `deviceId` names), noting which of them never answered.
    func runSceneStep(_ command: DeviceCommand, on ids: [String], deviceId: String, origin: CommandOrigin) async -> SceneStepReport {
        let started = store.tuyaReach.now()
        // A scene run is not a fresh habit: keep it out of the command log.
        let result = await HabitRecorder.suppressed {
            await perform(command, on: DeviceQuery(ids: ids), origin: origin, confirmed: true)
        }
        var report = Self.sceneReport(for: result, deviceIds: ids)
        if SceneStep.groupName(of: deviceId) != nil { report.deviceName = sceneDeviceName(deviceId) }
        noteUnanswered(&report, in: result, command: command, ids: ids, since: started)
        return report
    }

    /// Maps a controller result onto one scene step status: the worst member
    /// wins (any failure, else any unconfirmed, else done). A result that did
    /// not execute (unknown id, ambiguity) counts as not found.
    static func sceneReport(for result: CommandResult, deviceIds: [String]) -> SceneStepReport {
        let wanted = Set(deviceIds)
        let mine = result.outcomes.filter { wanted.contains($0.device.id) }
        let outcomes = mine.isEmpty ? Array(result.outcomes.prefix(1)) : mine
        guard case .executed = result.disposition, let first = outcomes.first else {
            return SceneStepReport(status: .failed(.notFound), detail: result.spokenSummary)
        }
        let status = worst(outcomes.map { Self.sceneStatus($0.status) })
        return SceneStepReport(status: status, deviceName: first.device.name, detail: result.spokenSummary)
    }

    /// Any failure, else any unconfirmed, else done.
    static func worst(_ statuses: [SceneStepStatus]) -> SceneStepStatus {
        statuses.first { !$0.wasSent } ?? statuses.first { $0 == .unconfirmed } ?? .done
    }

    static func sceneStatus(_ status: OutcomeStatus) -> SceneStepStatus {
        switch status {
        case .confirmed: return .done
        case .unverified: return .unconfirmed
        case .uncertain: return .failed(.noResponse)
        case .rejected, .keptOn: return .failed(.refused)
        case .denied(let why): return .failed(why.contains("offline") ? .offline : .unreachable)
        case .unsupported: return .failed(.cannotDo)
        }
    }
}
