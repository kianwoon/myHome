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

    public init(executor: SceneStepExecuting) {
        self.executor = executor
    }

    public init(controller: DeviceController) {
        self.executor = controller
    }

    public func run(_ scene: HomeScene, origin: CommandOrigin) async -> SceneRunResult {
        let name = scene.displayName
        // Steps per device, in first-seen device order; each list keeps the listed order.
        var order: [String] = []
        var byDevice: [String: [(index: Int, step: SceneStep)]] = [:]
        for (index, step) in scene.steps.enumerated() {
            if byDevice[step.deviceId] == nil { order.append(step.deviceId) }
            byDevice[step.deviceId, default: []].append((index, step))
        }
        AppLog.control.notice("MyHome: scene run steps=\(scene.steps.count, privacy: .public) devices=\(order.count, privacy: .public) origin=\(origin.rawValue, privacy: .public)")

        let executor = self.executor
        let width = max(executor.sceneParallelDevices, 1)
        var collected: [(index: Int, outcome: SceneStepOutcome)] = []
        await withTaskGroup(of: [(Int, SceneStepOutcome)].self) { group in
            var next = 0
            func startNext() {
                guard next < order.count else { return }
                let steps = byDevice[order[next]] ?? []
                let deviceId = order[next]
                next += 1
                group.addTask { @MainActor in
                    await Self.runDevice(deviceId, steps: steps, executor: executor, origin: origin)
                }
            }
            for _ in 0..<min(width, order.count) { startNext() }
            while let finished = await group.next() {
                collected.append(contentsOf: finished.map { ($0.0, $0.1) })
                startNext()
            }
        }
        let result = SceneRunResult(sceneName: name, outcomes: collected.sorted { $0.index < $1.index }.map(\.outcome))
        AppLog.control.notice("MyHome: scene done sent=\(result.sentCount, privacy: .public) of \(result.outcomes.count, privacy: .public)")
        return result
    }

    /// One device's steps, strictly in order.
    private static func runDevice(_ deviceId: String, steps: [(index: Int, step: SceneStep)], executor: SceneStepExecuting,
                                  origin: CommandOrigin) async -> [(Int, SceneStepOutcome)] {
        var outcomes: [(Int, SceneStepOutcome)] = []
        var knownName = executor.sceneDeviceName(deviceId)
        var blocked = false
        for (index, step) in steps {
            let report: SceneStepReport
            if blocked || Task.isCancelled {
                report = SceneStepReport(status: .failed(.skipped), deviceName: knownName)
            } else {
                report = await executor.executeSceneStep(step.action.command, deviceId: deviceId, origin: origin)
                if let reported = report.deviceName { knownName = reported }
                // Only a definite failure blocks the device's next steps. A
                // transport failure with an unknown outcome (a speaker slow to
                // wake) may still have landed, so the next step is tried.
                if case .failed(let failure) = report.status, failure != .noResponse { blocked = true }
            }
            outcomes.append((index, SceneStepOutcome(stepId: step.id, deviceId: deviceId, deviceName: knownName ?? unknownDeviceName,
                                                     action: step.action, status: report.status, detail: report.detail)))
        }
        return outcomes
    }

    // allow-hardcode: spoken UI copy for a step whose device is no longer in the registry.
    static let unknownDeviceName = "A device"
}

// MARK: - DeviceController as the executor

extension DeviceController: SceneStepExecuting {
    public var sceneParallelDevices: Int { config.parallelDevices }

    public func sceneDeviceName(_ deviceId: String) -> String? {
        if let group = SceneStep.groupName(of: deviceId) {
            let count = briturnMembers(ofGroup: group).count
            return count == 0 ? nil : Self.groupLabel(group, count: count)
        }
        return device(id: deviceId)?.name
    }

    /// A group target runs every member in one request, which the resolver
    /// classifies as the Briturn group (one group write, not one per light).
    public func executeSceneStep(_ command: DeviceCommand, deviceId: String, origin: CommandOrigin) async -> SceneStepReport {
        let ids = SceneStep.groupName(of: deviceId).map { briturnMembers(ofGroup: $0).map(\.id) } ?? [deviceId]
        guard !ids.isEmpty else { return SceneStepReport(status: .failed(.notFound)) }
        // A scene run is not a fresh habit: keep it out of the command log.
        let result = await HabitRecorder.suppressed {
            await perform(command, on: DeviceQuery(ids: ids), origin: origin, confirmed: true)
        }
        var report = Self.sceneReport(for: result, deviceIds: ids)
        if SceneStep.groupName(of: deviceId) != nil { report.deviceName = sceneDeviceName(deviceId) }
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
        let statuses = outcomes.map { Self.sceneStatus($0.status) }
        let status = statuses.first { !$0.wasSent } ?? statuses.first { $0 == .unconfirmed } ?? .done
        return SceneStepReport(status: status, deviceName: first.device.name, detail: result.spokenSummary)
    }

    private static func sceneStatus(_ status: OutcomeStatus) -> SceneStepStatus {
        switch status {
        case .confirmed: return .done
        case .unverified: return .unconfirmed
        case .uncertain: return .failed(.noResponse)
        case .rejected: return .failed(.refused)
        case .denied(let why): return .failed(why.contains("offline") ? .offline : .unreachable)
        case .unsupported: return .failed(.cannotDo)
        }
    }
}
