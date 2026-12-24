// baseline-guard:allow new source file, no prior baseline
// The housekeeper's scene tools: list, run, create, update, delete. Steps use
// the same handles and actions as `set`. Safety lives here, in code:
//  * create / update / delete NEVER apply: they stage the change in the scene
//    assistant and end the turn with a "Save?" question; only the household's
//    yes (from an origin that can confirm) applies it.
//  * run_scene is held to HousekeeperPolicy exactly like the equivalent
//    multi-device `set` over the scene's devices: a socket among them, or a
//    span over the room/device limits, asks first; otherwise it runs at once.
//  * a link or launch argument (origin .url / .diagnostic) may not run or
//    change scenes at all, matching the spoken-scene rule.
import Foundation

// allow-hardcode: tool names, descriptions and schemas are the model-facing contract (reviewed guidance).
extension HousekeeperTools {
    nonisolated static let sceneStepsSchema: JSONValue = .object([
        "type": .string("array"),
        "items": schema([
            "handles": property("array", "Device handles this step applies to", items: .object(["type": .string("string")])),
            "action": property("string", "What to do", enumValues: .array(HousekeeperAction.allCases.map { .string($0.rawValue) })),
            "value": .object(["description": .string("Number (level, color_temperature, fan_speed, volume) or mode/input name")]),
            "wait_seconds": property("number", "A timed pause instead of a device action (no handles or action): the steps after it start this many seconds later, e.g. fan on, wait_seconds 20, light on. \(AppSettings.sceneWaitSecondsRange.lowerBound) to \(AppSettings.sceneWaitSecondsRange.upperBound) seconds"),
        ], required: []),
    ])

    nonisolated static func stepsProperty(_ description: String) -> JSONValue {
        guard case .object(var object) = sceneStepsSchema else { return sceneStepsSchema }
        object["description"] = .string(description)
        return .object(object)
    }

    nonisolated static func stringList(_ description: String) -> JSONValue {
        property("array", description, items: .object(["type": .string("string")]))
    }

    nonisolated static let sceneDefinitions: [AgentToolDefinition] = [
        AgentToolDefinition(name: Name.listScenes.rawValue,
                            description: "List the household's saved scenes: name, extra phrases and steps in words, then any routines the app has noticed (numbered, not saved yet; use create_scene with from_routine to propose saving one).",
                            parameters: schema([:])),
        AgentToolDefinition(name: Name.runScene.rawValue,
                            description: "Run a saved scene by name (use it when the request means a routine: \"I'm heading to bed\" → the Good night scene). Held to the same confirmation rules as a multi-device set.",
                            parameters: schema(["scene": property("string", "Scene name or one of its phrases")], required: ["scene"])),
        AgentToolDefinition(name: Name.createScene.rawValue,
                            description: "Propose a NEW scene. It is not saved until the household confirms; say what you propose. Steps use the same handles and actions as set. Set from_last_actions to build it from what you just did (add steps for anything extra). The name must not be a command or yes/no, and must not repeat another scene's name or phrase.",
                            parameters: schema(["name": property("string", "Scene name, e.g. Study"),
                                                "phrases": stringList("Extra phrases that also run it, e.g. bedtime"),
                                                "steps": stepsProperty("Steps in the order they should run; steps on the same device run in order"),
                                                "from_last_actions": property("boolean", "Start from the devices changed most recently"),
                                                "from_routine": property("number", "Start from a noticed routine: its number in list_scenes"),
                                                "triggers": triggersProperty("Times to run it automatically, e.g. [{time: \"23:30\", days: [\"daily\"]}]. Only when the household asked for it")],
                                               required: ["name"])),
        AgentToolDefinition(name: Name.updateScene.rawValue,
                            description: "Propose a change to an existing scene (add, remove or replace steps, rename, add or remove phrases, or change when it runs automatically). Not applied until the household confirms. Adding a step for a device and action the scene already has replaces that step's value. \"Run good night every day at 11:30 pm\" -> add_triggers [{time: \"23:30\"}]; \"stop running good night automatically\" -> replace_triggers []; \"make study start at 9 on weekdays\" -> add_triggers [{time: \"09:00\", days: [\"weekdays\"]}] (and remove_triggers for the old time if they said to move it).",
                            parameters: schema(["scene": property("string", "The existing scene's name"),
                                                "new_name": property("string", "Rename it to this"),
                                                "add_steps": stepsProperty("Steps to add"),
                                                "remove_steps": stepsProperty("Steps to remove: the handles' steps for that action (action optional: all their steps)"),
                                                "replace_steps": stepsProperty("Replace ALL steps with these"),
                                                "add_phrases": stringList("Phrases to add"),
                                                "remove_phrases": stringList("Phrases to remove"),
                                                "add_triggers": triggersProperty("Automatic run times to add (an existing time gets the new days)"),
                                                "remove_triggers": triggersProperty("Automatic run times to remove (days optional: that time on any days)"),
                                                "replace_triggers": triggersProperty("Replace ALL automatic run times with these; [] stops it running automatically")],
                                               required: ["scene"])),
        AgentToolDefinition(name: Name.deleteScene.rawValue,
                            description: "Propose deleting a scene. Not applied until the household confirms.",
                            parameters: schema(["scene": property("string", "The scene's name")], required: ["scene"])),
    ]

    // allow-hardcode: wording returned to the model.
    static let sceneRefusedText = "scenes cannot be run or changed from a link or launch argument; nothing was done"
    static let noScenesText = "scenes are not available"

    /// Names and phrases for the system prompt (delimited untrusted data there).
    public func sceneListing() -> String {
        guard let scenes = sceneAssistant.store?.scenes, !scenes.isEmpty else { return "(none)" }
        return scenes.map { scene in
            scene.phrases.isEmpty ? scene.displayName : "\(scene.displayName) (also: \(scene.phrases.joined(separator: ", ")))"
        }.joined(separator: "\n")
    }

    /// "\n\nRoutines noticed (not saved): 1. …": empty when habit learning has nothing to suggest.
    func routineListing() -> String {
        guard let suggestions = habitAdvisor?.suggestions, !suggestions.isEmpty else { return "" }
        let lines = suggestions.enumerated().map { "\($0.offset + 1). \(sceneAssistant.summary(for: $0.element))" }
        return "\n\nRoutines noticed (not saved):\n" + lines.joined(separator: "\n")
    }

    /// The numbered noticed routine (1-based, as listed).
    private func routine(_ number: Int) -> HabitCandidate? {
        guard let suggestions = habitAdvisor?.suggestions, suggestions.indices.contains(number - 1) else { return nil }
        return suggestions[number - 1]
    }

    func executeScene(_ name: Name, _ arguments: [String: JSONValue]) async -> Outcome {
        guard let store = sceneAssistant.store else { return .error(Self.noScenesText) }
        if name == .listScenes {
            let scenes = store.scenes.isEmpty ? "(no scenes yet)" : store.scenes.map(sceneAssistant.describe).joined(separator: "\n")
            return .result(scenes + routineListing())
        }
        guard origin.canConfirm else {
            AppLog.assistant.info("scene tool refused for origin=\(self.origin.rawValue, privacy: .public)")
            return .error(Self.sceneRefusedText)
        }
        switch name {
        case .runScene: return await runScene(arguments)
        case .createScene: return createScene(arguments)
        case .updateScene: return updateScene(arguments)
        default: return deleteScene(arguments)
        }
    }

    // MARK: Run

    private func existingScene(_ arguments: [String: JSONValue]) -> Result<HomeScene, ArgumentProblem> {
        guard let asked = (arguments["scene"] ?? arguments["name"])?.stringValue, !asked.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .failure(ArgumentProblem(message: "scene needs the scene's name"))
        }
        guard let scene = sceneAssistant.scene(named: asked) else {
            let known = sceneListing()
            return .failure(ArgumentProblem(message: "no scene named \(asked); scenes: \(known.replacingOccurrences(of: "\n", with: "; "))"))
        }
        return .success(scene)
    }

    private func runScene(_ arguments: [String: JSONValue]) async -> Outcome {
        let scene: HomeScene
        switch existingScene(arguments) {
        case .success(let found): scene = found
        case .failure(let problem): return .error(problem.message)
        }
        guard !scene.deviceSteps.isEmpty else { return .error("\(scene.displayName) has no steps") }
        guard let command = scene.deviceSteps.lazy.compactMap(\.action.command).first else {
            return .error("\(scene.displayName) has no step this Mac can run")
        }
        // The policy over the scene's devices, as one multi-device set would be judged.
        let targets = sceneAssistant.targets(of: scene)
        let reason = policy.confirmationReason(for: targets, command: command, handles: handles)
        if scene.asksFirst || reason != nil {
            clearPendingConfirmation()
            return .confirmScene(sceneAssistant.stageRun(scene, reason: reason))
        }
        // The first stage only: a scene with a wait goes on in the registry after this turn.
        let started = await SceneRunRegistry.shared.start(scene, runner: SceneRunner(controller: controller), origin: .model)
        let result = started.first
        sceneRuns.append(result)
        actionNotes.append("ran scene \(scene.displayName): \(started.spokenText)")
        var text = started.detailText
        if started.continues {
            text += started.retrying.isEmpty
                ? "\nTell the household the scene is still going: its later steps run after the wait and are not done yet."
                : "\nTell the household the scene is still going and which devices it is still trying; their steps are not done yet."
        }
        if !result.allConfirmed {
            text += "\nTell the household exactly which steps were confirmed, which are unconfirmed and which failed; never call an unconfirmed one done."
        }
        return .result(text)
    }

    // MARK: Create / update / delete (staged only)

    private func createScene(_ arguments: [String: JSONValue]) -> Outcome {
        guard let name = arguments["name"]?.stringValue else { return .error("create_scene needs a name") }
        var actions: [SceneDraftItem] = []
        if arguments["from_last_actions"]?.looseBool == true {
            actions = sceneAssistant.recentActions.map { .device($0.targetId, $0.command) }
        }
        if let number = arguments["from_routine"]?.doubleValue.map({ Int($0.rounded()) }) {
            guard let routine = routine(number) else { return .error("no noticed routine number \(number); list_scenes shows the current ones") }
            actions += routine.steps.map { .device($0.targetId, $0.command) }
        }
        switch sceneSteps(arguments["steps"]) {
        case .success(let steps): actions += steps
        case .failure(let problem): return .error(problem.message)
        }
        let phrases = Self.strings(arguments["phrases"])
        var triggers: [SceneTrigger] = []
        switch Self.triggerSpecs(arguments["triggers"]) {
        case .success(let specs): triggers = (specs ?? []).map(\.trigger)
        case .failure(let problem): return .error(problem.message)
        }
        return stage(sceneAssistant.stageCreate(name: name, phrases: phrases, items: actions, triggers: triggers), note: "proposed new scene \(name)")
    }

    private func updateScene(_ arguments: [String: JSONValue]) -> Outcome {
        let scene: HomeScene
        switch existingScene(arguments) {
        case .success(let found): scene = found
        case .failure(let problem): return .error(problem.message)
        }
        var edit = SceneEdit()
        edit.rename = arguments["new_name"]?.stringValue
        edit.addPhrases = Self.strings(arguments["add_phrases"])
        edit.removePhrases = Self.strings(arguments["remove_phrases"])
        switch sceneSteps(arguments["add_steps"]) {
        case .success(let steps): edit.add = steps
        case .failure(let problem): return .error(problem.message)
        }
        if arguments["replace_steps"] != nil {
            switch sceneSteps(arguments["replace_steps"]) {
            case .success(let steps): edit.replaceAll = steps
            case .failure(let problem): return .error(problem.message)
            }
        }
        switch removals(arguments["remove_steps"]) {
        case .success(let list): edit.remove = list
        case .failure(let problem): return .error(problem.message)
        }
        switch (Self.triggerSpecs(arguments["add_triggers"]), Self.triggerSpecs(arguments["remove_triggers"]), Self.triggerSpecs(arguments["replace_triggers"])) {
        case (.success(let add), .success(let remove), .success(let replace)):
            edit.addTriggers = add ?? []
            edit.removeTriggers = remove ?? []
            edit.replaceTriggers = replace
        case (.failure(let problem), _, _), (_, .failure(let problem), _), (_, _, .failure(let problem)):
            return .error(problem.message)
        }
        return stage(sceneAssistant.stageUpdate(scene, edit: edit), note: "proposed changing scene \(scene.displayName)")
    }

    private func deleteScene(_ arguments: [String: JSONValue]) -> Outcome {
        switch existingScene(arguments) {
        case .failure(let problem): return .error(problem.message)
        case .success(let scene):
            clearPendingConfirmation()
            actionNotes.append("proposed deleting scene \(scene.displayName) (awaiting confirmation)")
            return .confirmScene(sceneAssistant.stageDelete(scene))
        }
    }

    private func stage(_ result: Result<String, SceneProblem>, note: String) -> Outcome {
        switch result {
        case .failure(let problem): return .error(problem.message)
        case .success(let question):
            clearPendingConfirmation()
            actionNotes.append("\(note) (awaiting confirmation)")
            return .confirmScene(question)
        }
    }

    // MARK: Arguments

    struct ArgumentProblem: Error { let message: String }

    static func strings(_ value: JSONValue?) -> [String] {
        switch value {
        case .array(let items)?: return items.compactMap(\.stringValue)
        case .string(let text)?: return [text]
        default: return []
        }
    }

    private func stepObjects(_ value: JSONValue?) -> Result<[[String: JSONValue]], ArgumentProblem> {
        switch value {
        case nil, .null?: return .success([])
        case .array(let items)?:
            var objects: [[String: JSONValue]] = []
            for item in items {
                guard case .object(let object) = item else { return .failure(ArgumentProblem(message: "each step must be an object with handles and action")) }
                objects.append(object)
            }
            return .success(objects)
        default: return .failure(ArgumentProblem(message: "steps must be an array of {handles, action, value}"))
        }
    }

    private func stepDevices(_ object: [String: JSONValue]) -> Result<[DeviceSummary], ArgumentProblem> {
        let (devices, unknown) = resolveHandles(object["handles"] ?? object["handle"])
        guard unknown.isEmpty, !devices.isEmpty else { return .failure(ArgumentProblem(message: unknownHandlesMessage(unknown))) }
        return .success(devices)
    }

    /// Steps as (device id, command) pairs. A fan's speed or level gets a power-on first,
    /// because a scene (unlike `set`) does not wake a sleeping fan by itself.
    /// A step with `wait_seconds` is a timed pause (held to the configured range), not a device action.
    private func sceneSteps(_ value: JSONValue?) -> Result<[SceneDraftItem], ArgumentProblem> {
        let objects: [[String: JSONValue]]
        switch stepObjects(value) {
        case .success(let list): objects = list
        case .failure(let problem): return .failure(problem)
        }
        var actions: [SceneDraftItem] = []
        for object in objects {
            if let seconds = object["wait_seconds"]?.doubleValue {
                actions.append(.wait(AppSettings.clampedSceneWait(Int(seconds.rounded()))))
                continue
            }
            guard let actionName = object["action"]?.stringValue?.lowercased(), let action = HousekeeperAction(rawValue: actionName) else {
                return .failure(ArgumentProblem(message: "action must be one of: \(HousekeeperAction.names)"))
            }
            let command: DeviceCommand
            switch action.command(value: object["value"]) {
            case .success(let built): command = built
            case .failure(let reason): return .failure(ArgumentProblem(message: reason.message))
            }
            switch stepDevices(object) {
            case .failure(let problem): return .failure(problem)
            case .success(let devices):
                for device in devices {
                    if Self.needsPowerFirst(command), device.kind == .fan, !Self.hasPowerOn(actions, device.id) {
                        actions.append(.device(device.id, .power(true)))
                    }
                    actions.append(.device(device.id, command))
                }
            }
        }
        return .success(actions)
    }

    /// Whether the steps built so far (since the last wait) already switch the device on.
    private static func hasPowerOn(_ items: [SceneDraftItem], _ id: String) -> Bool {
        for item in items.reversed() {
            switch item {
            case .wait: return false
            case .kept: continue
            case .device(let target, let command): if target == id && command == .power(true) { return true }
            }
        }
        return false
    }

    private func removals(_ value: JSONValue?) -> Result<[(String, SemanticCapability?)], ArgumentProblem> {
        let objects: [[String: JSONValue]]
        switch stepObjects(value) {
        case .success(let list): objects = list
        case .failure(let problem): return .failure(problem)
        }
        var list: [(String, SemanticCapability?)] = []
        for object in objects {
            if object["wait_seconds"] != nil {
                return .failure(ArgumentProblem(message: "a wait cannot be removed with remove_steps; use replace_steps with the steps and waits you want"))
            }
            var capability: SemanticCapability?
            if let actionName = object["action"]?.stringValue?.lowercased() {
                guard let action = HousekeeperAction(rawValue: actionName) else {
                    return .failure(ArgumentProblem(message: "action must be one of: \(HousekeeperAction.names)"))
                }
                // The value is irrelevant to which step is meant: any valid stand-in names the capability.
                capability = Self.capability(of: action)
            }
            switch stepDevices(object) {
            case .failure(let problem): return .failure(problem)
            case .success(let devices): list += devices.map { ($0.id, capability) }
            }
        }
        return .success(list)
    }

    private static func capability(of action: HousekeeperAction) -> SemanticCapability {
        switch action {
        case .powerOn, .powerOff: return .power
        case .level: return .level
        case .fanSpeed: return .fanSpeed
        case .colorTemperature: return .colorTemperature
        case .open, .close, .stop: return .openClose
        case .mode: return .mode
        case .volume: return .volume
        case .mute, .unmute: return .mute
        case .input: return .input
        }
    }
}
