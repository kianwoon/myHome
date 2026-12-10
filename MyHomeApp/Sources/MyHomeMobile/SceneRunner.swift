import Foundation
import TuyaCloud

/// Runs a scene's steps one after another, in the listed order. Never in
/// parallel: Briturn keeps only the newest queued adjustment and a power
/// command is refused while one is in flight. Every step goes through the
/// same toolbox paths as the agent's tools. A step that definitely failed
/// (offline, not found, cannot do it, refused) skips the later steps on the
/// same target; one with an unknown outcome does not.
@MainActor
struct SceneRunner {
    let context: HomeContext

    func run(_ scene: MobileScene) async -> SceneRunResult {
        let toolbox = HomeToolbox(context: context)
        let options = SceneOptions(context: context)
        var blocked = Set<String>()
        var outcomes: [SceneStepOutcome] = []
        for step in scene.steps {
            let target = toolbox.targets.target(key: step.targetKey)
            let status: SceneStepStatus
            if blocked.contains(step.targetKey) || Task.isCancelled {
                status = .failed(.skipped)
            } else {
                status = await execute(step.action, on: target, toolbox: toolbox)
                if case .failed(let failure) = status, failure.blocksTarget { blocked.insert(step.targetKey) }
            }
            outcomes.append(SceneStepOutcome(
                stepId: step.id, targetKey: step.targetKey,
                targetName: target?.name ?? String(localized: "scene.missingDevice"),
                summary: options.summary(of: step.action, target: target), status: status))
        }
        return SceneRunResult(sceneName: scene.displayName, outcomes: outcomes)
    }

    private func execute(_ action: MobileSceneAction, on target: HomeTarget?, toolbox: HomeToolbox) async -> SceneStepStatus {
        guard let target = target else { return .failed(.notFound) }
        switch action {
        case .power(let on): return status(await toolbox.setPower(target, on: on), target: target)
        case .datapoint(let dpId, let value): return await write(dpId, value, to: target, toolbox: toolbox)
        case .light(let look): return await adjust(look, target: target, toolbox: toolbox)
        case .unsupported: return .failed(.cannotDo)
        }
    }

    private func status(_ outcome: HomeToolbox.PowerOutcome, target: HomeTarget) -> SceneStepStatus {
        switch outcome {
        case .done: return .done
        // Some of a room moved: sent, not confirmed.
        case .partial: return .unconfirmed
        case .failed(let reason):
            switch reason {
            case "offline": return .failed(.offline)
            case "no_power_control": return .failed(.cannotDo)
            case "busy": return .failed(.busy)
            case "not_confirmed": return sendFailed(target) ? .failed(.noResponse) : .unconfirmed
            default: return .failed(.noResponse)
            }
        }
    }

    /// Whether the target's model recorded a real send error (a publish that threw), as
    /// opposed to a write that went out but was not read back. A room cannot tell.
    private func sendFailed(_ target: HomeTarget) -> Bool {
        switch target {
        case .item(.device(let row)):
            guard let code = context.deviceModel(row)?.errorCode else { return false }
            return code != DeviceModel.notConfirmedCode
        case .item(.lights): return context.briturn.errorCode != nil
        case .item, .room: return false
        }
    }

    private func write(_ dpId: String, _ value: TuyaJSON, to target: HomeTarget, toolbox: HomeToolbox) async -> SceneStepStatus {
        guard case .item(.device(let row)) = target, let model = context.deviceModel(row) else { return .failed(.cannotDo) }
        guard context.isReachable(row) else { return .failed(.offline) }
        // The datapoint must still be a writable control of the device, and the value must still fit it.
        guard let control = model.writableDatapoints.first(where: { $0.dpId == dpId && $0.kind != .text }),
              Self.fits(value, control) else { return .failed(.cannotDo) }
        switch await toolbox.writeDatapoint(model, dpId: dpId, value: value) {
        case .busy: return .failed(.busy)
        case .confirmed: return .done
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
    private let context: HomeContext

    init(context: HomeContext) {
        self.context = context
    }

    var isRunning: Bool { runningId != nil }

    /// Runs `scene` and returns its result; nil when another run is still going.
    @discardableResult
    func run(_ scene: MobileScene) async -> SceneRunResult? {
        guard runningId == nil else { return nil }
        runningId = scene.id
        result = nil
        let outcome = await SceneRunner(context: context).run(scene)
        result = outcome
        resultSceneId = scene.id
        runningId = nil
        return outcome
    }

    /// Fire-and-forget form for buttons.
    func start(_ scene: MobileScene) {
        Task { await run(scene) }
    }
}
