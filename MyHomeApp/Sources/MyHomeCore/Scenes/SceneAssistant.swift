// baseline-guard:allow new source file, no prior baseline
// The conversational side of scenes, shared by the housekeeper's scene tools,
// the "save that as X" utterance and the "Save as scene…" button:
//
//  * what was just done (the last multi-device action set) and the passive
//    `offer` built from it — never an open question, so the next utterance
//    ("study mode") still works;
//  * the ONE staged change waiting for the household's yes (save, delete or
//    a model-chosen scene run), applied only by `confirm(origin:)`, which the
//    coordinator reaches after its `canConfirm` check;
//  * name/phrase validation and the draft → scene conversion.
import Combine
import Foundation

public extension AppSettings {
    /// A set of actions is offered as a scene once it touched this many devices.
    static let defaultSceneOfferMinDevices = 2
    /// How long the "Save as scene…" offer stays up unanswered.
    static let defaultSceneOfferLifetime: TimeInterval = 600
}

/// One executed action: a device id (or group target) and the command that ran.
public struct SceneCandidate: Equatable, Sendable {
    public let targetId: String
    public let command: DeviceCommand

    public init(targetId: String, command: DeviceCommand) {
        self.targetId = targetId
        self.command = command
    }
}

/// "Save as scene…" — what the last action set did, in words.
public struct SceneOffer: Equatable, Sendable {
    public let actions: [SceneCandidate]
    public let summary: String
}

/// A change waiting for "yes".
public enum StagedSceneAction: Equatable, Sendable {
    case save(HomeScene, replacing: Bool)
    case delete(HomeScene)
    /// A scene to run that asks first, or that the model chose and the policy wants confirmed.
    case run(HomeScene)
}

public struct SceneProblem: Error, Equatable, Sendable {
    public let message: String
}

/// How update_scene changes a scene.
public struct SceneEdit {
    public var rename: String?
    /// Steps to add; a wait is appended, a device step replaces the first step of that device and capability.
    public var add: [SceneDraftItem] = []
    /// Remove the steps of a device, or only its steps of one capability. Waits are never removed this way.
    public var remove: [(String, SemanticCapability?)] = []
    /// Replaces every step.
    public var replaceAll: [SceneDraftItem]?
    public var addPhrases: [String] = []
    public var removePhrases: [String] = []
    /// Run-automatically times: added (same time replaces that time's days), removed, or all replaced (`[]` clears them).
    public var addTriggers: [TriggerSpec] = []
    public var removeTriggers: [TriggerSpec] = []
    public var replaceTriggers: [TriggerSpec]?

    public init() {}
}

@MainActor
public final class SceneAssistant: ObservableObject {
    public let controller: DeviceController
    public var parser: VoiceCommandParser
    public var store: SceneStore? { didSet { refreshOffer() } }
    public var offerLifetime: TimeInterval = AppSettings.defaultSceneOfferLifetime
    public var offerMinDevices: Int = AppSettings.defaultSceneOfferMinDevices

    @Published public private(set) var offer: SceneOffer?
    @Published public private(set) var staged: StagedSceneAction?

    private var last: [SceneCandidate] = []
    private var building: [SceneCandidate] = []
    private var dismissed: [SceneCandidate] = []
    private var expiry: Task<Void, Never>?

    public init(controller: DeviceController, parser: VoiceCommandParser = VoiceCommandParser()) {
        self.controller = controller
        self.parser = parser
    }

    public var hasPending: Bool { staged != nil }

    /// The short spoken form of the staged question (the screen keeps the full preview).
    public var spokenQuestion: String? {
        // allow-hardcode: spoken UI copy.
        switch staged {
        case .save(let scene, let replacing)?:
            // A schedule runs unattended, so the spoken question says it (the screen has the full preview).
            let schedule = scene.activeTriggers.isEmpty ? "" : ", " + SceneTrigger.runsText(scene.activeTriggers)
            return (replacing ? "Save the changes to \(scene.displayName)" : "Save \(scene.displayName) as a scene") + schedule + "?"
        case .delete(let scene)?: return "Delete \(scene.displayName)?"
        case .run(let scene)?: return "Run \(scene.displayName)?"
        case nil: return nil
        }
    }
    public func clearPending() { staged = nil }

    // MARK: - What was just done

    /// A new set of actions starts: the one being built is kept as "last" only
    /// when it was a multi-device set, so a later single command never
    /// replaces what "save that" refers to.
    public func beginActionSet() {
        if isMultiDevice(building) { last = building }
        building = []
        refreshOffer()
    }

    public func record(targetId: String, command: DeviceCommand) {
        let candidate = SceneCandidate(targetId: targetId, command: command)
        if !building.contains(candidate) { building.append(candidate) }
        refreshOffer()
    }

    /// The last multi-device action set, in the order it ran; empty when there is none.
    public var recentActions: [SceneCandidate] { isMultiDevice(building) ? building : last }

    private func isMultiDevice(_ actions: [SceneCandidate]) -> Bool {
        Set(actions.map(\.targetId)).count >= offerMinDevices
    }

    private func refreshOffer() {
        let actions = recentActions
        guard store != nil, !actions.isEmpty, actions != dismissed else {
            if offer != nil { offer = nil }
            expiry?.cancel()
            return
        }
        let draft = SceneDraft.make(name: "", actions: actions.map { ($0.targetId, $0.command) }, controller: controller)
        let next = SceneOffer(actions: actions, summary: SceneDraft.stepsText(draft.steps, controller: controller))
        guard next != offer else { return }
        offer = next
        expiry?.cancel()
        let lifetime = offerLifetime
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(lifetime * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.dismissOffer()
        }
    }

    public func dismissOffer() {
        dismissed = recentActions
        refreshOffer()
    }

    // MARK: - Lookup and wording

    /// The scene an utterance-like name refers to (same strict matching as speaking it).
    public func scene(named name: String) -> HomeScene? {
        guard let store else { return nil }
        return SceneMatcher().match(name, in: store.scenes)
    }

    /// "Study | also: focus | Study Fan on, LS speaker on → input AUX".
    public func describe(_ scene: HomeScene) -> String {
        var parts = [scene.displayName]
        if !scene.phrases.isEmpty { parts.append("also: " + scene.phrases.joined(separator: ", ")) }
        // allow-hardcode: wording shown to the model and the household.
        parts.append(scene.steps.isEmpty ? "no steps" : SceneDraft.stepsText(scene.steps, controller: controller))
        if !scene.triggers.isEmpty { parts.append(SceneTrigger.runsText(scene.triggers)) }
        return parts.joined(separator: " | ")
    }

    /// Every device a scene touches (a group step counts its lights), once each.
    public func targets(of scene: HomeScene) -> [DeviceSummary] {
        var seen = Set<String>()
        var result: [DeviceSummary] = []
        for step in scene.deviceSteps {
            let ids = SceneStep.groupName(of: step.deviceId).map { controller.briturnMembers(ofGroup: $0).map(\.id) } ?? [step.deviceId]
            for id in ids where seen.insert(id).inserted {
                if let device = controller.device(id: id) { result.append(controller.summary(for: device)) }
            }
        }
        return result
    }

    // MARK: - Staging (nothing is applied here)

    private func noStoreProblem() -> SceneProblem {
        // allow-hardcode: spoken UI copy.
        SceneProblem(message: "Scenes aren't available right now.")
    }

    /// A new scene from `actions`, validated; shared by the staged and the button path.
    private func buildNew(name: String, phrases: [String], items: [SceneDraftItem],
                          triggers: [SceneTrigger] = []) -> Result<(scene: HomeScene, preview: String), SceneProblem> {
        guard let store else { return .failure(noStoreProblem()) }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let phrases = Self.cleaned(phrases)
        if let problem = SceneNaming.problem(name: name, phrases: phrases, among: store.scenes, parser: parser) {
            return .failure(SceneProblem(message: problem))
        }
        let draft = SceneDraft.make(name: name, items: items, controller: controller)
        // allow-hardcode: spoken UI copy.
        guard draft.hasDeviceSteps else {
            let why = draft.unsupported.isEmpty ? "There is nothing to save as a scene yet." : "None of that can be saved in a scene (not saved: \(draft.unsupported.joined(separator: ", ")))."
            return .failure(SceneProblem(message: why))
        }
        let scene = HomeScene(name: name, phrases: phrases, steps: draft.steps, triggers: triggers)
        return .success((scene, Self.withTriggers(Self.withPhrases(draft.preview, phrases: phrases), triggers: triggers)))
    }

    public func stageCreate(name: String, phrases: [String], actions: [(String, DeviceCommand)],
                            triggers: [SceneTrigger] = []) -> Result<String, SceneProblem> {
        stageCreate(name: name, phrases: phrases, items: actions.map { .device($0.0, $0.1) }, triggers: triggers)
    }

    /// As above, with timed waits between the commands.
    public func stageCreate(name: String, phrases: [String], items: [SceneDraftItem],
                            triggers: [SceneTrigger] = []) -> Result<String, SceneProblem> {
        switch buildNew(name: name, phrases: phrases, items: items, triggers: triggers) {
        case .failure(let problem): return .failure(problem)
        case .success(let built):
            staged = .save(built.scene, replacing: false)
            // allow-hardcode: spoken UI copy.
            return .success("\(built.preview). Save?")
        }
    }

    public func stageUpdate(_ scene: HomeScene, edit: SceneEdit) -> Result<String, SceneProblem> {
        guard let store else { return .failure(noStoreProblem()) }
        var items = edit.replaceAll ?? expanded(scene.steps)
        for (target, capability) in edit.remove {
            items.removeAll { item in
                if case .kept(let step) = item {
                    return step.deviceId == target && (capability == nil || step.action.command?.capability == capability)
                }
                guard case .device(let id, let command) = item else { return false }
                return id == target && (capability == nil || command.capability == capability)
            }
        }
        for item in edit.add {
            guard case .device(let target, let command) = item else {
                items.append(item)
                continue
            }
            let index = items.firstIndex { existing in
                guard case .device(let id, let old) = existing else { return false }
                return id == target && old.capability == command.capability
            }
            if let index { items[index] = item } else { items.append(item) }
        }
        var phrases = scene.phrases
        for phrase in Self.cleaned(edit.addPhrases) where !phrases.contains(where: { SceneMatcher.tokens($0) == SceneMatcher.tokens(phrase) }) {
            phrases.append(phrase)
        }
        let removed = edit.removePhrases.map(SceneMatcher.tokens)
        phrases.removeAll { removed.contains(SceneMatcher.tokens($0)) }
        let name = (edit.rename ?? scene.name).trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = SceneNaming.problem(name: name, phrases: phrases, among: store.scenes, excluding: scene.id, parser: parser) {
            return .failure(SceneProblem(message: problem))
        }
        let draft = SceneDraft.make(name: name, items: items, controller: controller)
        // allow-hardcode: spoken UI copy.
        guard draft.hasDeviceSteps else { return .failure(SceneProblem(message: "That would leave \(name) with no steps; delete the scene instead.")) }
        let triggers = Self.editedTriggers(scene.triggers, edit: edit)
        let updated = HomeScene(id: scene.id, name: name, phrases: phrases, steps: draft.steps, triggers: triggers,
                                sharedExtras: scene.sharedExtras)
        staged = .save(updated, replacing: true)
        var preview = Self.withTriggers(Self.withPhrases(draft.preview, phrases: phrases), triggers: triggers)
        // allow-hardcode: spoken UI copy.
        if triggers.isEmpty, !scene.triggers.isEmpty { preview += ", no longer runs automatically" }
        // Replacing every step also takes away those only the iPhone or iPad can run: said before the yes.
        let lost = edit.replaceAll == nil ? 0 : scene.deviceSteps.filter { !controller.canRun($0) }.count
        // allow-hardcode: spoken UI copy.
        if lost > 0 { preview += ", removes \(lost) \(lost == 1 ? "step" : "steps") only your iPhone or iPad can run" }
        return .success("Update \(preview). Save?")
    }

    /// The scene's triggers after an edit: replaced wholesale, else removals then additions (a new time, or new days for an existing time).
    static func editedTriggers(_ current: [SceneTrigger], edit: SceneEdit) -> [SceneTrigger] {
        if let replacement = edit.replaceTriggers { return replacement.map(\.trigger) }
        var triggers = current
        triggers.removeAll { trigger in edit.removeTriggers.contains { $0.matches(trigger) } }
        for spec in edit.addTriggers {
            let new = spec.trigger
            if let index = triggers.firstIndex(where: { $0.hour == new.hour && $0.minute == new.minute }) {
                triggers[index].weekdays = new.weekdays
                triggers[index].enabled = true
            } else {
                triggers.append(new)
            }
        }
        return triggers
    }

    static func withTriggers(_ preview: String, triggers: [SceneTrigger]) -> String {
        triggers.isEmpty ? preview : "\(preview), \(SceneTrigger.runsText(triggers))"
    }

    public func stageDelete(_ scene: HomeScene) -> String {
        staged = .delete(scene)
        // allow-hardcode: spoken UI copy.
        return "Delete the scene \(scene.displayName) (\(scene.steps.count) \(scene.steps.count == 1 ? "step" : "steps")). Go ahead?"
    }

    /// `reason` is why the policy wants a yes; nil when the scene itself asks first.
    public func stageRun(_ scene: HomeScene, reason: String?) -> String {
        staged = .run(scene)
        let why = reason.map { " (\($0))" } ?? ""
        // allow-hardcode: spoken UI copy.
        return "Run \(scene.displayName): \(SceneDraft.stepsText(scene.steps, controller: controller))\(why). Go ahead?"
    }

    /// Group steps back to their lights, so an edit can touch one light and the result re-collapses.
    private func expanded(_ steps: [SceneStep]) -> [SceneDraftItem] {
        steps.flatMap { step -> [SceneDraftItem] in
            if let seconds = step.waitSeconds { return [.wait(seconds)] }
            // A step for a device this Mac does not know (yet) is kept too: the iPhone or iPad may know it.
            guard controller.canRun(step), controller.sceneOptions(forTarget: step.deviceId) != nil,
                  let command = controller.shownAction(for: step).command else { return [.kept(step)] }
            guard let group = SceneStep.groupName(of: step.deviceId) else { return [.device(step.deviceId, command)] }
            let members = controller.briturnMembers(ofGroup: group)
            return members.isEmpty ? [.device(step.deviceId, command)] : members.map { .device($0.id, command) }
        }
    }

    static func cleaned(_ phrases: [String]) -> [String] {
        phrases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func withPhrases(_ preview: String, phrases: [String]) -> String {
        guard !phrases.isEmpty, let colon = preview.firstIndex(of: ":") else { return preview }
        // allow-hardcode: spoken UI copy.
        let also = " (also: " + phrases.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ") + ")"
        return String(preview[..<colon]) + also + String(preview[colon...])
    }

    // MARK: - Applying

    /// The household said yes (the caller has checked the origin). Nil when nothing was staged.
    public func confirm(origin: CommandOrigin) async -> AssistantReply? {
        guard let action = staged, let store else { return nil }
        staged = nil
        let source = AssistantCoordinator.sceneSource
        // allow-hardcode: spoken UI copy.
        switch action {
        case .save(let scene, let replacing):
            // Re-checked now: the scenes may have changed since the question.
            if let problem = SceneNaming.problem(name: scene.name, phrases: scene.phrases, among: store.scenes, excluding: replacing ? scene.id : nil, parser: parser) {
                return AssistantReply(kind: .error, text: problem, source: source)
            }
            if replacing {
                guard store.scene(id: scene.id) != nil else { return AssistantReply(kind: .error, text: "\(scene.displayName) no longer exists; nothing was changed.", source: source) }
                store.update(scene)
            } else {
                store.add(scene)
            }
            dismissOffer()
            AppLog.assistant.info("scene saved by confirmation steps=\(scene.steps.count, privacy: .public) replacing=\(replacing, privacy: .public)")
            return AssistantReply(kind: .info, text: "Saved \(scene.displayName).", source: source)
        case .delete(let scene):
            store.delete(id: scene.id)
            AppLog.assistant.info("scene deleted by confirmation")
            return AssistantReply(kind: .info, text: "Deleted \(scene.displayName).", source: source)
        case .run(let scene):
            let started = await SceneRunRegistry.shared.start(scene, runner: SceneRunner(controller: controller), origin: origin)
            return AssistantReply(kind: started.anySent ? .executed : .error, text: started.detailText, source: source, spoken: started.spokenText)
        }
    }

    /// The button path: a click in the app is the household's own yes. Returns why not, or nil when saved.
    @discardableResult
    public func saveOffer(named name: String) -> String? {
        guard let current = offer else { return noStoreProblem().message }
        if let problem = saveActions(named: name, actions: current.actions.map { ($0.targetId, $0.command) }) { return problem }
        dismissOffer()
        return nil
    }

    /// Same button path for any list of actions (the offer, a learned habit): validated like a spoken save.
    @discardableResult
    public func saveActions(named name: String, actions: [(String, DeviceCommand)], triggers: [SceneTrigger] = []) -> String? {
        guard let store else { return noStoreProblem().message }
        switch buildNew(name: name, phrases: [], items: actions.map { .device($0.0, $0.1) }, triggers: triggers) {
        case .failure(let problem): return problem.message
        case .success(let built):
            store.add(built.scene)
            AppLog.assistant.info("scene saved from the app steps=\(built.scene.steps.count, privacy: .public)")
            return nil
        }
    }
}
