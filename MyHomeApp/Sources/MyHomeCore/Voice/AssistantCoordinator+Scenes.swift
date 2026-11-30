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
        // A scene runs several devices with no "Go ahead?", so it is held to the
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
        let result = await SceneRunner(controller: controller).run(scene, origin: origin)
        AppLog.assistant.info("scene reply sent=\(result.sentCount, privacy: .public) of \(result.outcomes.count, privacy: .public)")
        return AssistantReply(kind: result.anySent ? .executed : .error, text: result.detailText,
                              source: Self.sceneSource, spoken: result.spokenText)
    }
}
