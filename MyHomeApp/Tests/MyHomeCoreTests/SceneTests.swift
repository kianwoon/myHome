// baseline-guard:allow new test file, no prior baseline
import Foundation
import XCTest
@testable import MyHomeCore

/// Housekeeper transport that is never reached (the scene check runs first).
private final class SilentTransport: AgentTransport {
    var unavailableReason: String?
    var toolWire: AgentToolWire = .native
    var requestTimeout: TimeInterval = 1
    func complete(_ messages: [AgentMessage], tools: [AgentToolDefinition]) async throws -> AgentTurn {
        throw CancellationError()
    }
}

/// Bridge that echoes writes back (confirmed) unless `rejectDevices` names the target.
private final class SceneBridge: BridgeSending, @unchecked Sendable {
    private let lock = NSLock()
    private var sets: [String] = []
    var rejectDevices: Set<String> = []
    /// Device ids of every set request, in arrival order.
    var setTargets: [String] { lock.lock(); defer { lock.unlock() }; return sets }

    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        if payload["cmd"] as? String == "set", let id = payload["id"] as? String {
            lock.lock(); sets.append(id); lock.unlock()
            if rejectDevices.contains(id) { return ["ok": false, "error": "bad device id"] }
        }
        return ["ok": true, "dps": payload["dps"] as Any]
    }
}

/// Records every step the runner hands over; statuses are scripted per device.
@MainActor
private final class FakeExecutor: SceneStepExecuting {
    var names: [String: String] = [:]
    var statuses: [String: SceneStepStatus] = [:]
    var delays: [String: UInt64] = [:]
    var parallel = 4
    private(set) var events: [String] = []

    var sceneParallelDevices: Int { parallel }
    func sceneDeviceName(_ deviceId: String) -> String? { names[deviceId] }

    func executeSceneStep(_ command: DeviceCommand, deviceId: String, origin: CommandOrigin) async -> SceneStepReport {
        events.append("start \(deviceId) \(command)")
        if let delay = delays[deviceId] { try? await Task.sleep(nanoseconds: delay) }
        events.append("end \(deviceId) \(command)")
        return SceneStepReport(status: statuses[deviceId] ?? .done, deviceName: names[deviceId])
    }
}

final class SceneMatcherTests: XCTestCase {
    private let study = HomeScene(name: "Study")
    private let night = HomeScene(name: "Good night", phrases: ["bedtime"])
    private let matcher = SceneMatcher()
    private var scenes: [HomeScene] { [study, night] }

    private func assertRuns(_ phrase: String, _ scene: HomeScene, line: UInt = #line) {
        XCTAssertEqual(matcher.match(phrase, in: scenes)?.id, scene.id, phrase, line: line)
    }

    private func assertIgnored(_ phrase: String, line: UInt = #line) {
        XCTAssertNil(matcher.match(phrase, in: scenes), phrase, line: line)
    }

    func testPositives() {
        assertRuns("study", study)
        assertRuns("Study.", study)
        assertRuns("study mode", study)
        assertRuns("start study mode", study)
        assertRuns("activate study", study)
        assertRuns("begin study time", study)
        assertRuns("good night", night)
        assertRuns("Start good night", night)
        assertRuns("bedtime", night)
    }

    func testDeviceCommandsAreNeverHijacked() {
        assertIgnored("turn off study fan")
        assertIgnored("study fan on")
        assertIgnored("study fan")
        assertIgnored("start the study fan")
        assertIgnored("turn on the study lights")
        assertIgnored("stop study")
        assertIgnored("studying")
        assertIgnored("good night everyone")
        assertIgnored("")
        assertIgnored("   ")
        assertIgnored("mode")
        assertIgnored("start")
    }

    func testLongestMatchWinsAndBlankScenesAreIgnored() {
        let long = HomeScene(name: "Study mode")
        let blank = HomeScene(name: "  ", phrases: [""])
        XCTAssertEqual(matcher.match("study mode", in: [study, long])?.id, long.id)
        XCTAssertEqual(matcher.match("study", in: [study, long])?.id, study.id)
        XCTAssertNil(matcher.match("", in: [blank]))
        XCTAssertNil(matcher.match("mode", in: [blank]))
    }

    func testNameThatStartsWithALeadWordStillMatchesAsSpoken() {
        let run = HomeScene(name: "Run time")
        XCTAssertEqual(matcher.match("run time", in: [run])?.id, run.id)
    }
}

final class SceneModelTests: XCTestCase {
    func testCodableRoundTripKeepsEveryAction() throws {
        let actions: [SceneAction] = [.power(true), .level(40), .fanSpeed(3), .mode("sleep"), .volume(25), .mute(true), .input("analog")]
        let scene = HomeScene(name: "Study", phrases: ["focus"], steps: actions.map { SceneStep(deviceId: "dev-1", action: $0) })
        let decoded = try JSONDecoder().decode(HomeScene.self, from: JSONEncoder().encode(scene))
        XCTAssertEqual(decoded, scene)
        XCTAssertEqual(decoded.steps.map(\.action.command),
                       [.power(true), .level(40), .fanSpeed(3), .mode("sleep"), .volume(25), .mute(true), .input("analog")])
    }

    @MainActor
    func testStorePersistsAndReloads() {
        let defaults = UserDefaults(suiteName: "SceneTests-\(UUID())")!
        let store = SceneStore(defaults: defaults, announceDelay: 0)
        var renames = 0
        store.onNamesChanged = { renames += 1 }
        var scene = store.add(HomeScene(name: "Study"))
        XCTAssertEqual(renames, 1)
        scene.steps = [SceneStep(deviceId: "a", action: .power(false))]
        store.update(scene)
        XCTAssertEqual(renames, 1, "a step edit does not re-announce names")
        scene.name = "Study 2"
        store.update(scene)
        XCTAssertEqual(renames, 2)
        XCTAssertEqual(SceneStore(defaults: defaults).scenes, [scene])
        store.delete(id: scene.id)
        XCTAssertTrue(SceneStore(defaults: defaults).scenes.isEmpty)
    }

    @MainActor
    func testUnreadableStoredDataLoadsEmpty() {
        let defaults = UserDefaults(suiteName: "SceneTests-\(UUID())")!
        defaults.set(Data("not json".utf8), forKey: AppSettings.scenesKey)
        XCTAssertTrue(SceneStore(defaults: defaults).scenes.isEmpty)
    }
}

@MainActor
final class SceneRunnerTests: XCTestCase {
    func testSameDeviceStepsRunInListedOrderAndDifferentDevicesOverlap() async {
        let executor = FakeExecutor()
        executor.delays = ["speaker": 50_000_000]
        let scene = HomeScene(name: "Study", steps: [
            SceneStep(deviceId: "fan", action: .power(true)),
            SceneStep(deviceId: "speaker", action: .power(true)),
            SceneStep(deviceId: "speaker", action: .input("analog")),
            SceneStep(deviceId: "master", action: .power(false))
        ])
        let result = await SceneRunner(executor: executor).run(scene, origin: .dashboard)
        let speaker = executor.events.filter { $0.contains("speaker") }
        XCTAssertEqual(speaker, ["start speaker power(true)", "end speaker power(true)",
                                 "start speaker input(\"analog\")", "end speaker input(\"analog\")"])
        let firstSpeakerEnd = executor.events.firstIndex(of: "end speaker power(true)")!
        XCTAssertTrue(executor.events.firstIndex(of: "start master power(false)")! < firstSpeakerEnd, "other devices do not wait for the speaker")
        XCTAssertEqual(result.outcomes.map(\.deviceId), ["fan", "speaker", "speaker", "master"], "outcomes keep the scene's step order")
        XCTAssertEqual(result.spokenText, "Study done")
    }

    func testFailedStepIsNamedAndSkipsTheRestOfThatDevice() async {
        let executor = FakeExecutor()
        executor.names = ["fan": "Master fan", "speaker": "LS speaker"]
        executor.statuses = ["fan": .failed(.refused), "speaker": .unconfirmed]
        let scene = HomeScene(name: "Study", steps: [
            SceneStep(deviceId: "speaker", action: .power(true)),
            SceneStep(deviceId: "fan", action: .power(false)),
            SceneStep(deviceId: "fan", action: .level(30))
        ])
        let result = await SceneRunner(executor: executor).run(scene, origin: .siri)
        XCTAssertEqual(result.spokenText, "Study done, Master fan refused")
        XCTAssertEqual(executor.events.filter { $0.hasPrefix("start fan") }.count, 1, "the fan's second step is skipped")
        XCTAssertEqual(result.outcomes.last?.status, .failed(.skipped))
        XCTAssertTrue(result.detailText.contains("LS speaker: turn on — sent, not confirmed yet"), result.detailText)
    }

    func testUnknownOutcomeStillTriesTheNextStepOnThatDevice() async {
        let executor = FakeExecutor()
        executor.names = ["speaker": "LS speaker"]
        executor.statuses = ["speaker": .failed(.noResponse)]
        let scene = HomeScene(name: "Study", steps: [SceneStep(deviceId: "speaker", action: .power(true)),
                                                     SceneStep(deviceId: "speaker", action: .input("analog"))])
        let result = await SceneRunner(executor: executor).run(scene, origin: .voice)
        XCTAssertEqual(executor.events.filter { $0.hasPrefix("start speaker") }.count, 2, "a slow wake does not drop the input step")
        XCTAssertEqual(result.spokenText, "Study didn't run, LS speaker didn't respond")
    }

    func testNothingSentIsNotReportedAsOn() async {
        let executor = FakeExecutor()
        executor.names = ["fan": "Master fan"]
        executor.statuses = ["fan": .failed(.offline)]
        let night = HomeScene(name: "Night", steps: [SceneStep(deviceId: "fan", action: .power(true))])
        let result = await SceneRunner(executor: executor).run(night, origin: .text)
        XCTAssertEqual(result.spokenText, "Night didn't run, Master fan is offline")
        let empty = await SceneRunner(executor: executor).run(HomeScene(name: "Empty"), origin: .text)
        XCTAssertEqual(empty.spokenText, "Empty has no steps")
    }
}

/// Scenes on a KEF speaker that starts in standby.
@MainActor
final class SceneSpeakerTests: XCTestCase {
    private func standbySpeaker() async -> (controller: DeviceController, device: Device, speaker: FakeKEFSpeaker) {
        let defaults = UserDefaults(suiteName: "SceneSpeakerTests-\(UUID())")!
        let store = DeviceStore(bridge: NullKEFBridge(), defaults: defaults)
        let speaker = FakeKEFSpeaker(state: KEFState(power: .standby, volume: 20, muted: false, input: .wifi, maxVolume: 60))
        var kefConfig = KEFConfig.defaults
        kefConfig.readbackDelay = 0.01
        store.setKEFConfigForTest(kefConfig)
        store.setKEFClientFactoryForTest { _ in speaker }
        store.addKEFSpeaker(identity: KEFStoreTests.identity, address: "192.0.2.10", name: "LS speaker", room: "Study")
        let device = store.kefSpeakerDevices[0]
        await store.refreshKEF(device.id)
        let controller = DeviceController(store: store, config: ControlConfig(verifyTimeout: 1, confirmationDeviceThreshold: 10, settleInterval: 0.1))
        return (controller, device, speaker)
    }

    /// The "Working" scene: the speaker's plug comes on, it starts up in standby, and its only step is the input.
    func testInputStepAloneWakesASpeakerInStandby() async {
        let (controller, device, speaker) = await standbySpeaker()
        let scene = HomeScene(name: "Working", steps: [SceneStep(deviceId: device.id, action: .input("analog"))])
        let result = await SceneRunner(controller: controller).run(scene, origin: .voice)
        XCTAssertTrue(result.allConfirmed, result.detailText)
        XCTAssertEqual(speaker.state.power, .active)
        XCTAssertEqual(speaker.calls.filter { $0 != "read" }, ["input:analog"])
    }

    func testSpeakerPowerOnThenInputRunsInOrderFromStandby() async {
        let (controller, device, speaker) = await standbySpeaker()
        let options = controller.sceneOptions(for: device)
        XCTAssertEqual(options.inputs.map(\.label), KEFInput.selectable.map(\.label))
        let scene = HomeScene(name: "Study", steps: [SceneStep(deviceId: device.id, action: .power(true)),
                                                     SceneStep(deviceId: device.id, action: .input("analog"))])
        let result = await SceneRunner(controller: controller).run(scene, origin: .voice)
        XCTAssertTrue(result.allSent, result.detailText)
        XCTAssertEqual(speaker.state.power, .active)
        XCTAssertEqual(speaker.state.input, .analog)
        let writes = speaker.calls.filter { $0 != "read" }
        XCTAssertEqual(writes, ["power:true", "input:analog"], "power before input, nothing else written")
    }
}

/// The runner over a real DeviceController (scripted bridge), the way the app uses it.
@MainActor
final class SceneControllerTests: XCTestCase {
    private var bridge: SceneBridge!
    private var store: DeviceStore!
    private var controller: DeviceController!
    private var assistant: AssistantCoordinator!
    private var scenes: SceneStore!

    private let fan = ControlFixtures.device("fan-study", name: "Study Fan", category: "fs", room: "Study", spec: ControlFixtures.fanSpec)
    private let lamp = ControlFixtures.device("lamp-desk", name: "Desk Lamp", category: "dj", room: "Study", spec: ControlFixtures.lightSpec)

    override func setUp() {
        super.setUp()
        bridge = SceneBridge()
        let defaults = UserDefaults(suiteName: "SceneControllerTests-\(UUID())")!
        store = DeviceStore(bridge: bridge, defaults: defaults, reachConfig: TestReach.config)
        store.setRosterForTest([fan, lamp])
        store.applyStatus(fan.id, decoded: ["1": .bool(false), "2": .string("custom"), "3": .number(2)])
        store.applyStatus(lamp.id, decoded: ["1": .bool(false), "2": .number(300)])
        controller = DeviceController(store: store, config: ControlConfig(verifyTimeout: 0.2, confirmationDeviceThreshold: 2,
                                                                         retry: WriteRetryPolicy(maxRetries: 1, backoff: 0.01, minRemaining: 0)))
        assistant = AssistantCoordinator(controller: controller)
        scenes = SceneStore(defaults: defaults)
        assistant.scenes = scenes
        scenes.add(HomeScene(name: "Study", steps: [SceneStep(deviceId: fan.id, action: .power(true)),
                                                    SceneStep(deviceId: lamp.id, action: .power(true))]))
    }

    func testControllerRunConfirmsEachStepWithoutAskingToConfirm() async {
        let result = await SceneRunner(controller: controller).run(scenes.scenes[0], origin: .dashboard)
        XCTAssertTrue(result.allConfirmed, result.detailText)
        XCTAssertEqual(store.power(for: fan), true)
        XCTAssertEqual(store.power(for: lamp), true)
    }

    func testRejectedStepAndDeletedDeviceAreReported() async {
        bridge.rejectDevices = [lamp.id]
        var scene = scenes.scenes[0]
        scene.steps.append(SceneStep(deviceId: "gone", action: .power(false)))
        let result = await SceneRunner(controller: controller).run(scene, origin: .dashboard)
        XCTAssertEqual(result.spokenText, "Study done, Desk Lamp refused and A device wasn't found")
        XCTAssertTrue(result.detailText.contains("Couldn't turn on Desk Lamp: bad device id."), result.detailText)
    }

    func testUnsupportedActionIsAFailureNotASuccess() async {
        let scene = HomeScene(name: "Odd", steps: [SceneStep(deviceId: lamp.id, action: .fanSpeed(2))])
        let result = await SceneRunner(controller: controller).run(scene, origin: .dashboard)
        XCTAssertEqual(result.outcomes.map(\.status), [.failed(.cannotDo)])
        XCTAssertTrue(bridge.setTargets.isEmpty)
    }

    func testSpokenPhraseRunsTheSceneAndCommandsStayCommands() async {
        let reply = await assistant.handle("start study mode", origin: .voice)
        XCTAssertEqual(reply.source, AssistantCoordinator.sceneSource)
        XCTAssertEqual(reply.kind, .executed)
        XCTAssertEqual(reply.spokenText, "Study done")
        XCTAssertTrue(reply.text.contains("2 of 2 steps sent"), reply.text)
        XCTAssertEqual(store.power(for: fan), true)

        let command = await assistant.handle("turn off study fan", origin: .voice)
        XCTAssertEqual(command.source, AssistantCoordinator.grammarSource)
        XCTAssertEqual(store.power(for: fan), false)
        XCTAssertEqual(store.power(for: lamp), true, "the command touched only the fan")
    }

    func testASceneThatAsksFirstWaitsForTheYes() async throws {
        var study = try XCTUnwrap(assistant.scenes?.scenes.first)
        study.asksFirst = true
        assistant.scenes?.update(study)

        let ask = await assistant.handle("start study mode", origin: .voice)
        XCTAssertEqual(ask.kind, .needsConfirmation, ask.text)
        XCTAssertEqual(ask.spokenText, "Run Study?")
        XCTAssertTrue(bridge.setTargets.isEmpty, "nothing runs before the yes")

        _ = await assistant.handle("no", origin: .voice)
        let late = await assistant.handle("yes", origin: .voice)
        XCTAssertNotEqual(late.kind, .executed, "a no drops the question")
        XCTAssertTrue(bridge.setTargets.isEmpty)

        _ = await assistant.handle("start study mode", origin: .voice)
        let done = await assistant.handle("yes", origin: .voice)
        XCTAssertEqual(done.kind, .executed, done.text)
        XCTAssertEqual(bridge.setTargets.count, 2, "each step once")
    }

    func testInjectedOriginsCannotStartAScene() async {
        for origin in [CommandOrigin.url, .diagnostic] {
            let reply = await assistant.handle("study", origin: origin)
            XCTAssertEqual(reply.kind, .info)
            XCTAssertEqual(reply.source, AssistantCoordinator.sceneSource)
        }
        XCTAssertTrue(bridge.setTargets.isEmpty)
    }

    func testBareSceneNameIsAnAnswerWhileTheHousekeeperAsks() async {
        let agent = HousekeeperAgent(controller: controller, tools: HousekeeperTools(controller: controller, notes: HouseholdNotes(fileURL: nil)),
                                     transport: SilentTransport(), limits: HousekeeperLimits(turnTimeout: 1, requestTimeout: 1))
        agent.memory.ask("Which room?", after: "turn on the fan", actions: [], at: Date())
        assistant.housekeeper = agent
        let reply = await assistant.sceneReply("study", intent: .unknown("study"), origin: .voice)
        XCTAssertNil(reply, "an open question gets the answer, not the Study scene")
        XCTAssertTrue(bridge.setTargets.isEmpty)
    }

    func testBriturnLightsNamedAfterTheirRoomAreOneGroupEntry() async {
        let lights = (1...3).map { Device(id: "bt-\($0)", name: "study room", ip: "192.0.2.\($0)", version: "3.3",
                                          category: "briturn", group: "study room", online: true) }
        let named = Device(id: "bt-9", name: "Desk strip", ip: "192.0.2.9", version: "3.3", category: "briturn", group: "study room", online: true)
        store.setRosterForTest([fan] + lights + [named])
        let targets = controller.sceneTargets()
        let labels = targets.map(\.label)
        XCTAssertFalse(labels.contains("study room"), "no per-light duplicates")
        XCTAssertTrue(labels.contains("Desk strip") && labels.contains("Study Fan"), "\(labels)")
        let group = SceneStep.groupTarget("study room")
        XCTAssertEqual(targets.filter { $0.id == group }.map(\.label), ["study room lights (4)"])
        XCTAssertEqual(controller.sceneDeviceName(group), "study room lights (4)")
        XCTAssertNotNil(controller.sceneOptions(forTarget: group))
        let missing = await controller.executeSceneStep(.power(false), deviceId: SceneStep.groupTarget("attic"), origin: .dashboard)
        XCTAssertEqual(missing.status, .failed(.notFound))
    }

    func testEditorOptionsFollowTheDevice() {
        let options = controller.sceneOptions(for: fan)
        XCTAssertEqual(options.modes, ["custom", "nature", "sleep"])
        XCTAssertEqual(options.fanSpeedRange, 1...6)
        XCTAssertTrue(options.supports(.power))
        let lampOptions = controller.sceneOptions(for: lamp)
        XCTAssertFalse(lampOptions.supports(.fanSpeed))
        XCTAssertFalse(lampOptions.supports(.input))
    }

    func testEveryOfferedSpeakerInputPlans() {
        let speaker = ControlFixtures.device("kef-1", name: "LS speaker", category: "kef")
        let profile = DeviceProfile(device: speaker, state: DeviceState(dps: [:], capabilities: []), isBriturn: false, kef: KEFState(maxVolume: 60))
        XCTAssertEqual(KEFInput.selectable.count, 6)
        for input in KEFInput.selectable {
            guard case .success = CapabilityMap.plan(.input(input.wireValue), for: profile) else { return XCTFail("\(input.wireValue) does not plan") }
        }
    }
}
