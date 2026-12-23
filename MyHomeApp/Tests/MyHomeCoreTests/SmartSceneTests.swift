// baseline-guard:allow new test file, no prior baseline
import Foundation
import XCTest
@testable import MyHomeCore

/// Bridge that echoes writes back as confirmed and records every request.
private final class EchoBridge: BridgeSending, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[String: Any]] = []
    var requests: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return log }
    func count(_ cmd: String) -> Int { requests.filter { $0["cmd"] as? String == cmd }.count }
    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        lock.lock(); log.append(payload); lock.unlock()
        return ["ok": true, "dps": payload["dps"] as Any]
    }
}

/// Scripted model: queued turns, records what it was shown.
@MainActor
private final class ScriptedModel: AgentTransport {
    var unavailableReason: String?
    var toolWire: AgentToolWire = .native
    var requestTimeout: TimeInterval = 10
    var turns: [AgentTurn] = []
    var seen: [[AgentMessage]] = []

    func complete(_ messages: [AgentMessage], tools: [AgentToolDefinition]) async throws -> AgentTurn {
        seen.append(messages)
        guard !turns.isEmpty else { return AgentTurn(text: "Very good.") }
        return turns.removeFirst()
    }

    var toolResults: [String] {
        seen.flatMap { $0 }.compactMap { if case .tool(_, _, let content) = $0 { return content }; return nil }
    }
}

private func toolCall(_ name: String, _ arguments: [String: JSONValue] = [:], id: String = "call-1") -> AgentToolCall {
    AgentToolCall(id: id, name: name, arguments: arguments)
}

private func list(_ values: [String]) -> JSONValue { .array(values.map(JSONValue.string)) }

private func step(_ handles: [String], _ action: String, _ value: JSONValue? = nil) -> JSONValue {
    var object: [String: JSONValue] = ["handles": list(handles), "action": .string(action)]
    if let value { object["value"] = value }
    return .object(object)
}

// MARK: - Model-only checks (no devices)

final class SmartSceneModelTests: XCTestCase {
    func testCoverRoundTripsAndMapsToTheCommand() throws {
        let scene = HomeScene(name: "Open up", steps: [SceneStep(deviceId: "c", action: .cover(.open)), SceneStep(deviceId: "c", action: .cover(.stop))])
        let decoded = try JSONDecoder().decode(HomeScene.self, from: JSONEncoder().encode(scene))
        XCTAssertEqual(decoded, scene)
        XCTAssertEqual(decoded.steps.map(\.action.command), [.cover(.open), .cover(.stop)])
        XCTAssertEqual(SceneAction.cover(.close).command?.capability, .openClose)
        XCTAssertEqual(SceneAction(.cover(.close)), .cover(.close))
        XCTAssertNil(SceneAction(.color(RGB(red: 1, green: 2, blue: 3))))
        XCTAssertNil(SceneAction(.colorTemperature(30)))
    }

    func testSceneStoredBeforeCoverExistedStillDecodes() throws {
        // Written by the v1 encoder (synthesised enum Codable), captured before `cover` was added.
        let legacy = #"""
        [{"id":"00000000-0000-0000-0000-0000000000A1","name":"Study","phrases":["focus"],
          "steps":[{"id":"00000000-0000-0000-0000-0000000000B1","deviceId":"fan-1","action":{"power":{"_0":true}}},
                   {"id":"00000000-0000-0000-0000-0000000000B2","deviceId":"fan-1","action":{"level":{"_0":40}}},
                   {"id":"00000000-0000-0000-0000-0000000000B3","deviceId":"spk","action":{"input":{"_0":"analog"}}}]}]
        """#
        let scenes = try JSONDecoder().decode([HomeScene].self, from: Data(legacy.utf8))
        XCTAssertEqual(scenes.first?.steps.map(\.action), [.power(true), .level(40), .input("analog")])
        XCTAssertEqual(scenes.first?.phrases, ["focus"])
    }

    func testNamesThatWouldHijackOrCollideAreRefused() {
        let parser = VoiceCommandParser()
        let existing = [HomeScene(name: "Study", phrases: ["focus"]), HomeScene(name: "Good night", phrases: ["bedtime"])]
        func problem(_ name: String, _ phrases: [String] = [], excluding: UUID? = nil) -> String? {
            SceneNaming.problem(name: name, phrases: phrases, among: existing, excluding: excluding, parser: parser)
        }
        XCTAssertNotNil(problem("turn off the fan"), "a command")
        XCTAssertNotNil(problem("yes"), "a confirmation")
        XCTAssertNotNil(problem("no"), "a cancel")
        XCTAssertNotNil(problem("how many lights are on"), "a question")
        XCTAssertNotNil(problem("   "), "empty")
        XCTAssertNotNil(problem("Study"), "duplicate name")
        XCTAssertNotNil(problem("study."), "duplicate name, punctuation ignored")
        XCTAssertNotNil(problem("Reading", ["Bedtime"]), "phrase of another scene")
        XCTAssertNotNil(problem("Reading", ["turn on the fan"]), "phrase that is a command")
        XCTAssertNotNil(problem("Reading", ["book", "book"]), "repeated phrase")
        XCTAssertNotNil(problem("Reading", [""]), "empty phrase")
        XCTAssertNil(problem("Reading", ["book time"]))
        XCTAssertNil(problem("Study", ["focus"], excluding: existing[0].id), "a scene may keep its own words")
    }

    func testNestedSceneStepsSurviveTheTextToolWire() {
        let line = #"{"tool":"create_scene","arguments":{"name":"Study","phrases":["focus"],"steps":[{"handles":["fan-to2l"],"action":"power_on"},{"handles":["light-lamp"],"action":"level","value":40}]}}"#
        let call = TextToolProtocol.parse(line).calls.first
        XCTAssertEqual(call?.name, "create_scene")
        guard case .array(let steps)? = call?.arguments["steps"] else { return XCTFail("steps lost: \(String(describing: call))") }
        XCTAssertEqual(steps.count, 2)
        XCTAssertEqual(steps[1].objectValue?["value"]?.doubleValue, 40)
        XCTAssertEqual(call?.arguments["phrases"], .array([.string("focus")]))
    }

    func testSaveThatParsing() {
        XCTAssertEqual(SceneSaveRequest.parse("save that as study mode")?.name, "Study")
        XCTAssertEqual(SceneSaveRequest.parse("Save this as Good Night.")?.name, "Good night")
        XCTAssertEqual(SceneSaveRequest.parse("save that as a scene called movie")?.name, "Movie")
        XCTAssertNil(SceneSaveRequest.parse("save the file as study"))
        XCTAssertNil(SceneSaveRequest.parse("save that"))
        XCTAssertNil(SceneSaveRequest.parse("study mode"))
    }
}

// MARK: - With devices

@MainActor
final class SmartSceneTests: XCTestCase {
    private var bridge: EchoBridge!
    private var store: DeviceStore!
    private var controller: DeviceController!
    private var model: ScriptedModel!
    private var agent: HousekeeperAgent!
    private var assistant: AssistantCoordinator!
    private var scenes: SceneStore!

    private let fan = ControlFixtures.device("bf00000000000to2l", name: "Study Fan", category: "fs", room: "Study room", spec: ControlFixtures.fanSpec)
    private let lamp = ControlFixtures.device("bf000000000000lamp", name: "Desk Lamp", category: "dj", room: "Study room", spec: ControlFixtures.lightSpec)
    private let computer = ControlFixtures.device("bf0000000000009ppe", name: "Main computer", category: "cz", room: "Study room")
    private let livingFan = ControlFixtures.device("bf000000000000xf2y", name: "Living Fan", category: "fs", room: "Living room", spec: ControlFixtures.fanSpec)
    private let curtain = ControlFixtures.device("bf0000000000curt", name: "Study Curtain", category: "cl", room: "Study room", spec: ControlFixtures.curtainSpec)
    private let tails = ["8e6d", "931d", "84f1"]

    private var lights: [Device] {
        tails.map { ControlFixtures.device("briturn-aabbccdd\($0)", name: "study room", category: "briturn", group: "study room") }
    }

    private func handle(_ device: Device) -> String { agent.tools.handles.handle(for: device.id) ?? device.id }

    override func setUp() {
        super.setUp()
        bridge = EchoBridge()
        let defaults = UserDefaults(suiteName: "SmartSceneTests-\(UUID())")!
        store = DeviceStore(bridge: bridge, defaults: defaults, reachConfig: TestReach.config)
        store.setRosterForTest([fan, lamp, computer, livingFan, curtain] + lights)
        store.applyStatus(fan.id, decoded: ["1": .bool(false), "3": .number(2)])
        store.applyStatus(livingFan.id, decoded: ["1": .bool(true), "3": .number(3)])
        store.applyStatus(lamp.id, decoded: ["1": .bool(false), "2": .number(300)])
        store.applyStatus(computer.id, decoded: ["1": .bool(true)])
        for light in lights { store.setBriturnStatus(light.id, DeviceStore.BriturnState(on: true, rawPower: 0x23, mode: 97, r: 255, g: 255, b: 255, w: 0)) }
        let bridge = self.bridge!
        let store = self.store!
        store.briturnLANReadHook = { device in
            guard let prev = store.briturnStatus[device.id] else { return nil }
            guard let last = bridge.requests.last(where: { $0["cmd"] as? String == "briturnset" && $0["id"] as? String == device.id }) else { return prev }
            let on = last["on"] as? Bool ?? prev.on
            return DeviceStore.BriturnState(on: on, rawPower: on ? 0x23 : 0x24, mode: prev.mode, r: prev.r, g: prev.g, b: prev.b, w: 0)
        }
        controller = DeviceController(store: store, config: ControlConfig(verifyTimeout: 0.2, confirmationDeviceThreshold: 20,
                                                                         retry: WriteRetryPolicy(maxRetries: 1, backoff: 0.01, minRemaining: 0)))
        model = ScriptedModel()
        agent = HousekeeperAgent(controller: controller, tools: HousekeeperTools(controller: controller, notes: HouseholdNotes(fileURL: nil)),
                                 transport: model, limits: HousekeeperLimits(turnTimeout: 20, requestTimeout: 10))
        assistant = AssistantCoordinator(controller: controller)
        assistant.timeouts = AssistantTimeouts(planner: 5, command: 5)
        scenes = SceneStore(defaults: defaults, announceDelay: 0)
        assistant.scenes = scenes
        assistant.housekeeper = agent
    }

    private func createCall(_ name: String, phrases: [String] = [], steps: [JSONValue]) -> AgentToolCall {
        var arguments: [String: JSONValue] = ["name": .string(name), "steps": .array(steps)]
        if !phrases.isEmpty { arguments["phrases"] = list(phrases) }
        return toolCall("create_scene", arguments)
    }

    private func studySteps() -> [JSONValue] {
        [step([handle(fan)], "power_on"), step([handle(lamp)], "level", .number(40))]
    }

    // MARK: Create / confirm

    func testCreateStagesADraftAndOnlyYesSavesIt() async {
        model.turns = [AgentTurn(text: "", toolCalls: [createCall("Study", phrases: ["focus"], steps: studySteps())])]
        let ask = await assistant.handle("make a study scene with the fan and the lamp", origin: .text)
        XCTAssertEqual(ask.kind, .needsConfirmation, ask.text)
        XCTAssertTrue(ask.text.hasSuffix("Save?"), ask.text)
        XCTAssertEqual(SpokenPhrasing.text(for: ask), "Save Study as a scene?", "the spoken form is the short question, not the preview")
        XCTAssertTrue(ask.text.contains("Study (also: \u{201C}focus\u{201D}): Study Fan on, Desk Lamp level 40%"), ask.text)
        XCTAssertTrue(scenes.scenes.isEmpty, "nothing is saved before the yes")
        XCTAssertTrue(assistant.hasPendingConfirmation)
        let done = await assistant.handle("yes", origin: .text)
        XCTAssertEqual(done.text, "Saved Study.")
        XCTAssertEqual(scenes.scenes.count, 1)
        XCTAssertEqual(scenes.scenes[0].name, "Study")
        XCTAssertEqual(scenes.scenes[0].phrases, ["focus"])
        XCTAssertEqual(scenes.scenes[0].steps.map(\.action), [.power(true), .level(40)])
        XCTAssertEqual(scenes.scenes[0].steps.map(\.deviceId), [fan.id, lamp.id])
        XCTAssertFalse(assistant.hasPendingConfirmation)
    }

    func testNoAnswersCancelsAndAnyOtherRequestDropsTheDraft() async {
        model.turns = [AgentTurn(text: "", toolCalls: [createCall("Study", steps: studySteps())])]
        _ = await assistant.handle("make a study scene", origin: .text)
        let cancelled = await assistant.handle("no", origin: .text)
        XCTAssertEqual(cancelled.text, "Cancelled.")
        XCTAssertTrue(scenes.scenes.isEmpty)
        XCTAssertFalse(assistant.hasPendingConfirmation)

        model.turns = [AgentTurn(text: "", toolCalls: [createCall("Study", steps: studySteps())])]
        _ = await assistant.handle("make a study scene", origin: .text)
        model.turns = [AgentTurn(text: "It is evening.")]
        _ = await assistant.handle("what time is it", origin: .text)
        let late = await assistant.handle("yes", origin: .text)
        XCTAssertTrue(scenes.scenes.isEmpty, "a stale draft is not saved by a later yes: \(late.text)")
    }

    func testInjectedOriginsCannotConfirmOrStageSceneChanges() async {
        model.turns = [AgentTurn(text: "", toolCalls: [createCall("Study", steps: studySteps())])]
        _ = await assistant.handle("make a study scene", origin: .text)
        for origin in [CommandOrigin.url, .diagnostic] {
            let refused = await assistant.handle("yes", origin: origin)
            XCTAssertEqual(refused.kind, .info, refused.text)
            XCTAssertTrue(scenes.scenes.isEmpty, "a link can never say yes")
            XCTAssertTrue(assistant.hasPendingConfirmation)
        }
        _ = await assistant.handle("yes", origin: .text)
        XCTAssertEqual(scenes.scenes.count, 1)

        // And a link cannot stage a change or run a scene in the first place.
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("delete_scene", ["scene": .string("Study")])]), AgentTurn(text: "Sorry.")]
        let injected = await assistant.handle("delete my scenes", origin: .url)
        XCTAssertNotEqual(injected.kind, .needsConfirmation)
        XCTAssertFalse(assistant.hasPendingConfirmation)
        XCTAssertTrue(model.toolResults.last?.contains("link or launch argument") == true, model.toolResults.last ?? "")
        XCTAssertEqual(scenes.scenes.count, 1)
    }

    func testToolRefusesBadNamesWithASpokenReason() async {
        model.turns = [AgentTurn(text: "", toolCalls: [createCall("turn off the fan", steps: studySteps())]), AgentTurn(text: "Pick another name.")]
        let reply = await assistant.handle("make a scene called turn off the fan", origin: .text)
        XCTAssertNotEqual(reply.kind, .needsConfirmation)
        XCTAssertFalse(assistant.hasPendingConfirmation)
        XCTAssertTrue(model.toolResults.contains { $0.contains("ERROR") && $0.contains("can't name a scene") }, "\(model.toolResults)")
        scenes.add(HomeScene(name: "Study", steps: [SceneStep(deviceId: fan.id, action: .power(true))]))
        model.turns = [AgentTurn(text: "", toolCalls: [createCall("study", steps: studySteps())]), AgentTurn(text: "That name is taken.")]
        _ = await assistant.handle("make another study scene", origin: .text)
        XCTAssertTrue(model.toolResults.contains { $0.contains("already belongs to the scene Study") }, "\(model.toolResults)")
        XCTAssertEqual(scenes.scenes.count, 1)
    }

    func testStepsThatCannotBeSavedAreListedNeverDropped() async {
        let steps = [step([handle(fan)], "power_on"), step([handle(lamp)], "color_temperature", .number(20))]
        model.turns = [AgentTurn(text: "", toolCalls: [createCall("Warm", steps: steps)])]
        let ask = await assistant.handle("make a warm scene", origin: .text)
        XCTAssertEqual(ask.kind, .needsConfirmation, ask.text)
        XCTAssertTrue(ask.text.contains("not saved: Set Desk Lamp to 20% cool white"), ask.text)
        _ = await assistant.handle("yes", origin: .text)
        XCTAssertEqual(scenes.scenes.first?.steps.count, 1)
    }

    func testFanSpeedStepGetsAPowerOnFirst() async {
        model.turns = [AgentTurn(text: "", toolCalls: [createCall("Breeze", steps: [step([handle(fan)], "fan_speed", .number(3))])])]
        _ = await assistant.handle("make a breeze scene", origin: .text)
        _ = await assistant.handle("yes", origin: .text)
        XCTAssertEqual(scenes.scenes.first?.steps.map(\.action), [.power(true), .fanSpeed(3)], "a scene does not wake a sleeping fan by itself")
    }

    // MARK: Draft conversion

    func testDraftCollapsesAWholeBriturnGroupIntoOneGroupStep() {
        let all = lights.map { ($0.id, DeviceCommand.power(false)) }
        let draft = SceneDraft.make(name: "Night", actions: [(fan.id, .power(false))] + all, controller: controller)
        XCTAssertEqual(draft.steps.map(\.deviceId), [fan.id, SceneStep.groupTarget("study room")])
        XCTAssertTrue(draft.unsupported.isEmpty)
        XCTAssertEqual(draft.preview, "Night: Study Fan off, study room lights (3) off")

        let partial = SceneDraft.make(name: "Night", actions: Array(all.prefix(2)), controller: controller)
        XCTAssertEqual(partial.steps.map(\.deviceId), lights.prefix(2).map(\.id), "two of three lights stay individual")

        let mixed = SceneDraft.make(name: "Mixed", actions: [(lights[0].id, .power(false)), (lights[1].id, .power(false)), (lights[2].id, .level(30))], controller: controller)
        XCTAssertEqual(mixed.steps.count, 3, "the group is only collapsed when every light carries the same action")
    }

    func testEditorOffersCoverToCurtains() {
        XCTAssertTrue(controller.sceneOptions(for: curtain).supports(.openClose))
        XCTAssertFalse(controller.sceneOptions(for: lamp).supports(.openClose))
    }

    func testDraftListsUnsupportedCommandsAndUnknownDevices() {
        let draft = SceneDraft.make(name: "Odd", actions: [(fan.id, .power(true)), (lamp.id, .color(RGB(red: 255, green: 0, blue: 0))),
                                                          (lamp.id, .play("jazz")), ("gone", .power(true))], controller: controller)
        XCTAssertEqual(draft.steps.map(\.action), [.power(true)])
        XCTAssertEqual(draft.unsupported.count, 3)
        XCTAssertTrue(draft.preview.contains("not saved:"), draft.preview)
        XCTAssertTrue(draft.preview.hasPrefix("Odd: Study Fan on"), draft.preview)
    }

    func testToolSavedGroupStepsAreStoredAsAGroupTarget() async {
        let handles = lights.map(handle)
        model.turns = [AgentTurn(text: "", toolCalls: [createCall("Dark", steps: [step(handles, "power_off")])])]
        _ = await assistant.handle("make a dark scene", origin: .text)
        _ = await assistant.handle("yes", origin: .text)
        XCTAssertEqual(scenes.scenes.first?.steps.map(\.deviceId), [SceneStep.groupTarget("study room")])
    }

    // MARK: Waits

    func testToolCanCreateASceneWithAWaitStep() async {
        let wait: JSONValue = .object(["wait_seconds": .number(20)])
        model.turns = [AgentTurn(text: "", toolCalls: [createCall("Breeze", steps: [step([handle(fan)], "power_on"), wait, step([handle(lamp)], "power_on")])])]
        let ask = await assistant.handle("fan, wait twenty seconds, then the lamp", origin: .text)
        XCTAssertEqual(ask.kind, .needsConfirmation, ask.text)
        XCTAssertTrue(ask.text.contains("Study Fan on, then wait 20 s, then Desk Lamp on"), ask.text)
        _ = await assistant.handle("yes", origin: .text)
        let saved = scenes.scenes.first?.steps
        XCTAssertEqual(saved?.map(\.isWait), [false, true, false])
        XCTAssertEqual(saved?[1].waitSeconds, 20)
    }

    func testAWaitIsClampedToTheConfiguredMaximumWhenSaved() {
        let long = HomeScene(name: "Long", steps: [SceneStep(deviceId: fan.id, action: .power(true)), SceneStep.wait(seconds: 20)])
        var raw = long
        raw.steps[1].waitSeconds = 99_999
        scenes.add(raw)
        XCTAssertEqual(scenes.scenes.first?.steps[1].waitSeconds, AppSettings.sceneWaitSecondsRange.upperBound)
    }

    func testRenamingASceneKeepsItsWaitInPlace() async {
        scenes.add(HomeScene(name: "Study", steps: [SceneStep(deviceId: fan.id, action: .power(true)), .wait(seconds: 30),
                                                    SceneStep(deviceId: lamp.id, action: .level(40))]))
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("update_scene", ["scene": .string("Study"), "new_name": .string("Desk time")])])]
        let ask = await assistant.handle("rename the study scene", origin: .text)
        XCTAssertEqual(ask.kind, .needsConfirmation, ask.text)
        _ = await assistant.handle("yes", origin: .text)
        let saved = scenes.scenes[0]
        XCTAssertEqual(saved.name, "Desk time")
        XCTAssertEqual(saved.steps.map(\.isWait), [false, true, false], "the wait stays between its steps")
        XCTAssertEqual(saved.steps[1].waitSeconds, 30)
    }

    // MARK: Update / delete

    func testUpdateRenamesAddsAndRemovesStepsThenAsksBeforeSaving() async {
        scenes.add(HomeScene(name: "Study", phrases: ["focus"], steps: [SceneStep(deviceId: fan.id, action: .power(true)),
                                                                        SceneStep(deviceId: lamp.id, action: .level(40))]))
        let args: [String: JSONValue] = ["scene": .string("Study"), "new_name": .string("Desk time"),
                                         "remove_steps": .array([step([handle(fan)], "power_on")]),
                                         "add_steps": .array([step([handle(lamp)], "level", .number(80)), step([handle(curtain)], "open")]),
                                         "add_phrases": list(["work"]), "remove_phrases": list(["focus"])]
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("update_scene", args)])]
        let ask = await assistant.handle("change the study scene", origin: .text)
        XCTAssertEqual(ask.kind, .needsConfirmation, ask.text)
        XCTAssertTrue(ask.text.hasPrefix("Update Desk time"), ask.text)
        XCTAssertEqual(scenes.scenes[0].name, "Study", "unchanged until the yes")
        _ = await assistant.handle("yes", origin: .text)
        let saved = scenes.scenes[0]
        XCTAssertEqual(saved.name, "Desk time")
        XCTAssertEqual(saved.phrases, ["work"])
        XCTAssertEqual(saved.steps.map(\.action), [.level(80), .cover(.open)], "the same device+action is replaced in place")
    }

    func testDeleteAsksThenRemoves() async {
        scenes.add(HomeScene(name: "Study", steps: [SceneStep(deviceId: fan.id, action: .power(true))]))
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("delete_scene", ["scene": .string("study mode")])])]
        let ask = await assistant.handle("delete the study scene", origin: .text)
        XCTAssertEqual(ask.kind, .needsConfirmation, ask.text)
        XCTAssertEqual(scenes.scenes.count, 1)
        let done = await assistant.handle("yes", origin: .text)
        XCTAssertEqual(done.text, "Deleted Study.")
        XCTAssertTrue(scenes.scenes.isEmpty)
    }

    func testListScenesNamesPhrasesAndSteps() async {
        scenes.add(HomeScene(name: "Good night", phrases: ["bedtime"], steps: [SceneStep(deviceId: fan.id, action: .power(false)),
                                                                              SceneStep(deviceId: curtain.id, action: .cover(.close))]))
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("list_scenes")]), AgentTurn(text: "One scene.")]
        _ = await assistant.handle("what scenes do I have", origin: .text)
        XCTAssertTrue(model.toolResults.contains("Good night | also: bedtime | Study Fan off, Study Curtain close"), "\(model.toolResults)")
        XCTAssertTrue(agent.systemPrompt().contains("<scenes>\nGood night (also: bedtime)\n</scenes>"))
    }

    // MARK: Model-chosen runs follow HousekeeperPolicy

    func testModelRunSceneIsHeldToTheSamePolicyAsTheEquivalentSet() async {
        scenes.add(HomeScene(name: "Study", steps: [SceneStep(deviceId: fan.id, action: .power(true)), SceneStep(deviceId: lamp.id, action: .power(true))]))
        scenes.add(HomeScene(name: "Shutdown", steps: [SceneStep(deviceId: computer.id, action: .power(false)), SceneStep(deviceId: fan.id, action: .power(false))]))
        scenes.add(HomeScene(name: "Everywhere", steps: [SceneStep(deviceId: fan.id, action: .power(true)), SceneStep(deviceId: livingFan.id, action: .power(true))]))
        agent.tools.policy = HousekeeperPolicy(maxDevicesAcrossRoomsWithoutConfirm: 1)
        let policy = agent.tools.policy
        let assistantOfScenes = agent.tools.sceneAssistant

        // Same room, no socket: both the scene and the equivalent set run at once.
        XCTAssertNil(policy.confirmationReason(for: assistantOfScenes.targets(of: scenes.scenes[0]), command: .power(true), handles: agent.tools.handles))
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("run_scene", ["scene": .string("Study")])]), AgentTurn(text: "Study is on.")]
        let ran = await assistant.handle("I'm going to study", origin: .voice)
        XCTAssertEqual(ran.kind, .executed, ran.text)
        XCTAssertFalse(assistant.hasPendingConfirmation)
        XCTAssertEqual(store.power(for: fan), true)

        // A socket among the targets: asks first, exactly as `set` on that socket does.
        XCTAssertNotNil(policy.confirmationReason(for: assistantOfScenes.targets(of: scenes.scenes[1]), command: .power(false), handles: agent.tools.handles))
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("run_scene", ["scene": .string("Shutdown")])])]
        let ask = await assistant.handle("shut everything down", origin: .voice)
        XCTAssertEqual(ask.kind, .needsConfirmation, ask.text)
        XCTAssertTrue(ask.text.contains("socket"), ask.text)
        XCTAssertEqual(store.power(for: computer), true, "nothing runs before the yes")
        let done = await assistant.handle("yes", origin: .voice)
        XCTAssertEqual(done.kind, .executed, done.text)
        XCTAssertEqual(store.power(for: computer), false)

        // Across rooms past the device limit: asks, exactly as the equivalent multi-room set does.
        XCTAssertNotNil(policy.confirmationReason(for: assistantOfScenes.targets(of: scenes.scenes[2]), command: .power(true), handles: agent.tools.handles))
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("run_scene", ["scene": .string("Everywhere")])])]
        let sweep = await assistant.handle("all fans on", origin: .voice)
        XCTAssertEqual(sweep.kind, .needsConfirmation, sweep.text)
        XCTAssertTrue(sweep.text.contains("across 2 rooms"), sweep.text)
    }

    func testModelRunOfASceneThatAsksFirstAlwaysAsksOnce() async {
        var study = HomeScene(name: "Study", steps: [SceneStep(deviceId: fan.id, action: .power(true))])
        study.asksFirst = true
        scenes.add(study)
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("run_scene", ["scene": .string("Study")])])]
        let ask = await assistant.handle("I'm going to study", origin: .voice)
        XCTAssertEqual(ask.kind, .needsConfirmation, ask.text)
        XCTAssertEqual(store.power(for: fan), false, "nothing runs before the yes")
        let done = await assistant.handle("yes", origin: .voice)
        XCTAssertEqual(done.kind, .executed, done.text)
        XCTAssertEqual(store.power(for: fan), true)
    }

    func testModelRunSceneIsRefusedFromALinkAndReportsFailures() async {
        scenes.add(HomeScene(name: "Study", steps: [SceneStep(deviceId: fan.id, action: .power(true))]))
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("run_scene", ["scene": .string("Study")])]), AgentTurn(text: "Done.")]
        _ = await assistant.handle("start studying", origin: .url)
        XCTAssertEqual(store.power(for: fan), false)

        scenes.add(HomeScene(name: "Lost", steps: [SceneStep(deviceId: "gone", action: .power(true))]))
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("run_scene", ["scene": .string("Lost")])]), AgentTurn(text: "All set.")]
        let reply = await assistant.handle("head over to the lost place", origin: .voice)
        XCTAssertTrue(reply.text.contains("Not done:"), "a failed scene step is never hidden by the model's words: \(reply.text)")
        XCTAssertEqual(reply.kind, .error)
    }

    // MARK: Save what I just did

    func testSaveThatAsBuildsTheDraftFromTheLastExecutedActions() async {
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("set", ["handles": list([handle(fan), handle(lamp)]), "action": .string("power_on")])]),
                       AgentTurn(text: "Both on.")]
        let acted = await assistant.handle("fan and lamp on", origin: .text)
        XCTAssertEqual(acted.kind, .executed, acted.text)
        XCTAssertEqual(assistant.sceneAssistant.recentActions.map(\.targetId).sorted(), [fan.id, lamp.id].sorted())

        let ask = await assistant.handle("save that as study mode", origin: .text)
        XCTAssertEqual(ask.kind, .needsConfirmation, ask.text)
        XCTAssertTrue(ask.text.hasPrefix("Study: "), ask.text)
        XCTAssertTrue(ask.text.hasSuffix("Save?"), ask.text)
        XCTAssertTrue(scenes.scenes.isEmpty)
        let refused = await assistant.handle("yes", origin: .url)
        XCTAssertEqual(refused.kind, .info)
        XCTAssertTrue(scenes.scenes.isEmpty)
        _ = await assistant.handle("yes", origin: .text)
        XCTAssertEqual(scenes.scenes.first?.name, "Study")
        XCTAssertEqual(Set(scenes.scenes[0].steps.map(\.deviceId)), [fan.id, lamp.id])
        XCTAssertEqual(scenes.scenes[0].steps.map(\.action), [.power(true), .power(true)])
        let run = await assistant.handle("study mode", origin: .voice)
        XCTAssertEqual(run.source, AssistantCoordinator.sceneSource)
    }

    func testSaveThatWithNothingToSaveOrFromALinkChangesNothing() async {
        let none = await assistant.handle("save that as study", origin: .text)
        XCTAssertEqual(none.text, AssistantCoordinator.sceneNothingToSaveText)
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("set", ["handles": list([handle(fan), handle(lamp)]), "action": .string("power_on")])]), AgentTurn(text: "On.")]
        _ = await assistant.handle("fan and lamp on", origin: .text)
        let injected = await assistant.handle("save that as study", origin: .url)
        XCTAssertEqual(injected.text, AssistantCoordinator.sceneSaveRefusedText)
        XCTAssertFalse(assistant.hasPendingConfirmation)
        // A single-device command does not replace what "that" refers to.
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("set", ["handles": list([handle(curtain)]), "action": .string("open")])]), AgentTurn(text: "Open.")]
        _ = await assistant.handle("open the curtain", origin: .text)
        XCTAssertEqual(Set(assistant.sceneAssistant.recentActions.map(\.targetId)), [fan.id, lamp.id])
    }

    func testSaveThatFromAPlannerCompoundCommandWorksWithoutAHousekeeper() async {
        assistant.housekeeper = nil
        let reply = await assistant.handle("turn on study fan and turn on desk lamp", origin: .text)
        XCTAssertEqual(reply.kind, .executed, reply.text)
        let ask = await assistant.handle("save this as desk setup", origin: .text)
        XCTAssertEqual(ask.kind, .needsConfirmation, ask.text)
        _ = await assistant.handle("yes", origin: .text)
        XCTAssertEqual(scenes.scenes.first?.name, "Desk setup")
        XCTAssertEqual(scenes.scenes.first?.steps.count, 2)
    }

    func testSceneOfferIsPassiveAndTheButtonSavesWithoutAConfirmation() async {
        scenes.add(HomeScene(name: "Study", steps: [SceneStep(deviceId: curtain.id, action: .cover(.open))]))
        XCTAssertNil(assistant.sceneOffer)
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("set", ["handles": list([handle(fan), handle(lamp)]), "action": .string("power_on")])]), AgentTurn(text: "Both on.")]
        _ = await assistant.handle("fan and lamp on", origin: .text)
        let offer = assistant.sceneOffer
        XCTAssertNotNil(offer, "two devices changed: offered")
        XCTAssertTrue(offer?.summary.contains("Study Fan on") == true, offer?.summary ?? "")
        XCTAssertFalse(agent.hasPendingQuestion, "an offer is not a question")
        XCTAssertFalse(assistant.hasOpenQuestion)
        XCTAssertFalse(assistant.hasPendingConfirmation)
        // The next utterance still works as usual.
        let next = await assistant.handle("study mode", origin: .voice)
        XCTAssertEqual(next.source, AssistantCoordinator.sceneSource)

        XCTAssertNotNil(assistant.sceneAssistant.saveOffer(named: "yes"), "the button path validates names too")
        XCTAssertNotNil(assistant.sceneAssistant.saveOffer(named: "Study"), "a duplicate name is refused")
        XCTAssertNil(assistant.sceneAssistant.saveOffer(named: "Fan and lamp"))
        XCTAssertEqual(scenes.scenes.map(\.name), ["Study", "Fan and lamp"])
        XCTAssertNil(assistant.sceneOffer, "saved: the offer is gone")
    }

    func testSingleDeviceCommandsAreNotOfferedAndDismissingHidesTheOffer() async {
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("set", ["handles": list([handle(fan)]), "action": .string("power_on")])]), AgentTurn(text: "On.")]
        _ = await assistant.handle("fan on", origin: .text)
        XCTAssertNil(assistant.sceneOffer)
        model.turns = [AgentTurn(text: "", toolCalls: [toolCall("set", ["handles": list([handle(fan), handle(lamp)]), "action": .string("power_off")])]), AgentTurn(text: "Off.")]
        _ = await assistant.handle("fan and lamp off", origin: .text)
        XCTAssertNotNil(assistant.sceneOffer)
        assistant.sceneAssistant.dismissOffer()
        XCTAssertNil(assistant.sceneOffer)
    }

    // MARK: A group step through the real controller

    func testBriturnGroupStepRunsAsOneStepAndIsNotReportedFailed() async {
        let group = SceneStep.groupTarget("study room")
        let scene = HomeScene(name: "Dark", steps: [SceneStep(deviceId: group, action: .power(false))])
        let result = await SceneRunner(controller: controller).run(scene, origin: .dashboard)
        XCTAssertEqual(result.outcomes.count, 1, "one step, one outcome for the whole group")
        XCTAssertTrue(result.outcomes[0].status.wasSent, "confirmed or unconfirmed, never failed: \(result.detailText)")
        XCTAssertEqual(result.outcomes[0].deviceName, "study room lights (3)")
        // What the controller really does with a group request: every member is written on its own transport.
        XCTAssertEqual(bridge.count("briturnset"), 3, "\(bridge.requests)")
        XCTAssertEqual(bridge.count("briturnsetgroup"), 0, "the controller never sends a group write on this path")
        XCTAssertEqual(Set(bridge.requests.compactMap { $0["id"] as? String }), Set(lights.map(\.id)))
        for light in lights { XCTAssertEqual(store.briturnStatus[light.id]?.on, false) }
    }
}
