// baseline-guard:allow new source file, no prior baseline
// Scenes in the conversation flow: an utterance that IS a scene's name or
// phrase (SceneMatcher is strict, see there) runs the scene before the
// housekeeper / planner see it. The reply speaks only the short outcome
// (AssistantReply.spoken); the HUD keeps the per-step detail.
import Foundation

extension AssistantCoordinator {
    /// Replies produced by running a scene.
    public static let sceneSource = "scene"
    // allow-hardcode: spoken UI copy.
    static let sceneRefusedText = "A scene can't be started from here."

    /// nil when the utterance is not a scene call (the normal pipeline continues).
    func sceneReply(_ utterance: String, intent: ParsedIntent, origin: CommandOrigin) async -> AssistantReply? {
        switch intent {
        case .confirm, .cancel: return nil
        default: break
        }
        // A bare "study" may be the answer to the housekeeper's "which room?":
        // never let it fire a scene while a question is open.
        guard housekeeper?.hasPendingQuestion != true else { return nil }
        guard let store = scenes, let scene = SceneMatcher().match(utterance, in: store.scenes) else { return nil }
        // A scene runs several devices, usually with no "Go ahead?", so it is held to the
        // same rule as a confirmation: input any local process can inject
        // (myhome://say, --say) may not start it.
        guard origin.canConfirm else {
            AppLog.assistant.info("scene refused for origin=\(origin.rawValue, privacy: .public)")
            return AssistantReply(kind: .info, text: Self.sceneRefusedText, source: Self.sceneSource)
        }
        // Like any new command, it supersedes anything still waiting for a yes.
        pending = []
        pendingChoice = nil
        housekeeper?.tools.clearPendingConfirmation()
        // "Ask before running": the same staged yes as any other scene question. One with nothing to do just says so.
        if scene.asksFirst, !scene.deviceSteps.isEmpty {
            let question = sceneAssistant.stageRun(scene, reason: nil)
            return AssistantReply(kind: .needsConfirmation, text: question, source: Self.sceneSource, spoken: sceneAssistant.spokenQuestion)
        }
        // Returns after the first stage: a scene with a wait goes on in the registry, so voice never blocks on it.
        let started = await SceneRunRegistry.shared.start(scene, runner: SceneRunner(controller: controller), origin: origin)
        let result = started.first
        AppLog.assistant.info("scene reply sent=\(result.sentCount, privacy: .public) of \(result.outcomes.count, privacy: .public) continues=\(started.continues, privacy: .public)")
        return AssistantReply(kind: started.anySent ? .executed : .error, text: started.detailText,
                              source: Self.sceneSource, spoken: started.spokenText)
    }

    // allow-hardcode: spoken UI copy.
    static let sceneSaveRefusedText = "A scene can't be saved from here; nothing was changed."
    static let sceneNothingToSaveText = "There's nothing I just did to save as a scene."

    /// "save that as study mode": stages a scene from the last multi-device
    /// action set and asks "Save?" (the same yes as any confirmation). nil
    /// when the utterance is not that request.
    func saveThatReply(_ utterance: String, intent: ParsedIntent, origin: CommandOrigin) -> AssistantReply? {
        switch intent {
        case .confirm, .cancel: return nil
        default: break
        }
        guard housekeeper?.hasPendingQuestion != true, scenes != nil, let request = SceneSaveRequest.parse(utterance) else { return nil }
        guard origin.canConfirm else {
            AppLog.assistant.info("scene save refused for origin=\(origin.rawValue, privacy: .public)")
            return AssistantReply(kind: .info, text: Self.sceneSaveRefusedText, source: Self.sceneSource)
        }
        pending = []
        pendingChoice = nil
        housekeeper?.tools.clearPendingConfirmation()
        let actions = sceneAssistant.recentActions
        guard !actions.isEmpty else { return AssistantReply(kind: .info, text: Self.sceneNothingToSaveText, source: Self.sceneSource) }
        switch sceneAssistant.stageCreate(name: request.name, phrases: [], actions: actions.map { ($0.targetId, $0.command) }) {
        case .success(let question):
            return AssistantReply(kind: .needsConfirmation, text: question, source: Self.sceneSource, spoken: sceneAssistant.spokenQuestion)
        case .failure(let problem): return AssistantReply(kind: .error, text: problem.message, source: Self.sceneSource)
        }
    }

    /// "yes" to a staged scene change; nil when none is staged.
    func runPendingScene() async -> AssistantReply? {
        await sceneAssistant.confirm(origin: .model)
    }

    /// Remembers what a result actually sent, for "save that as …".
    func recordForScene(_ result: CommandResult) {
        for outcome in result.outcomes where outcome.status.wasSent {
            sceneAssistant.record(targetId: outcome.device.id, command: result.command)
        }
    }
}
