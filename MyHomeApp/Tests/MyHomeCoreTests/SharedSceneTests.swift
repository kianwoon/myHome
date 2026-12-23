import Foundation
import HomeSync
import XCTest
@testable import MyHomeCore

private final class EchoBridge: BridgeSending, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[String: Any]] = []
    var writes: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return log.filter { $0["dps"] != nil } }
    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        lock.lock(); log.append(payload); lock.unlock()
        return ["ok": true, "dps": payload["dps"] as Any]
    }
}

/// Scenes shared with the iPhone and iPad: nothing a device wrote may be lost on its way through the Mac.
@MainActor
final class SharedSceneTests: XCTestCase {
    private let curtain = ControlFixtures.device("bf0000000000curt", name: "Study Curtain", category: "cl", room: "Study", spec: ControlFixtures.curtainSpec)
    private let fan = ControlFixtures.device("bf00000000000fan1", name: "Study Fan", category: "fs", room: "Study", spec: ControlFixtures.fanSpec)
    private let light = ControlFixtures.device("briturn-aabbccdd0001", name: "study room", category: "briturn", group: "Study Room")
    private var bridge: EchoBridge!
    private var defaults: UserDefaults!
    private var controller: DeviceController!
    private var coding: SharedSceneCoding { controller.sharedSceneCoding }

    override func setUp() {
        super.setUp()
        bridge = EchoBridge()
        defaults = UserDefaults(suiteName: "SharedSceneTests-\(UUID())")!
        let store = DeviceStore(bridge: bridge, defaults: defaults, reachConfig: TestReach.config)
        store.setRosterForTest([curtain, fan, light])
        store.applyStatus(curtain.id, decoded: ["1": .string("stop")])
        store.applyStatus(fan.id, decoded: ["1": .bool(false), "3": .number(2)])
        controller = DeviceController(store: store, config: ControlConfig(verifyTimeout: 0.2, retry: WriteRetryPolicy(maxRetries: 0, backoff: 0.01, minRemaining: 0)))
    }

    private func json(_ data: Data?) throws -> SyncJSON { try JSONDecoder().decode(SyncJSON.self, from: XCTUnwrap(data)) }

    /// Every step kind the iPhone writes, plus things no app knows yet.
    private let phoneScene = #"""
    {"id":"00000000-0000-0000-0000-0000000000A1","name":"Working","icon":"figure.walk","future":{"a":[1,2.5,null]},"steps":[
     {"id":"00000000-0000-0000-0000-0000000000B1","targetKey":"tuya:bf00000000000fan1","action":{"kind":"power","on":true}},
     {"id":"00000000-0000-0000-0000-0000000000B2","targetKey":"tuya:bf0000000000curt","action":{"kind":"datapoint","dpId":"1","value":"open"}},
     {"id":"00000000-0000-0000-0000-0000000000B3","targetKey":"tuya:bf00000000000fan1","action":{"kind":"datapoint","dpId":"3","value":4}},
     {"id":"00000000-0000-0000-0000-0000000000B4","targetKey":"speaker:kef:000000000001","action":{"kind":"input","input":"analog"}},
     {"id":"00000000-0000-0000-0000-0000000000B5","targetKey":"speaker:kef:000000000001","action":{"kind":"volume","level":30}},
     {"id":"00000000-0000-0000-0000-0000000000B6","targetKey":"cast:cast:abc","action":{"kind":"mute","on":true}},
     {"id":"00000000-0000-0000-0000-0000000000B7","targetKey":"","action":{"kind":"wait","seconds":5}},
     {"id":"00000000-0000-0000-0000-0000000000B8","targetKey":"briturn:study room","action":{"kind":"light","look":{"kind":"brightness","brightness":40}}},
     {"id":"00000000-0000-0000-0000-0000000000B9","targetKey":"briturn:study room","action":{"kind":"light","look":{"kind":"colour","hex":"#FF0000","brightness":50}}},
     {"id":"00000000-0000-0000-0000-0000000000BA","targetKey":"room:tuya:Study","action":{"kind":"power","on":false}},
     {"id":"00000000-0000-0000-0000-0000000000BB","targetKey":"robot:7","action":{"kind":"dance","style":"waltz"}}]}
    """#

    func testAPhoneSceneComesBackFromTheMacUnchanged() throws {
        let data = Data(phoneScene.utf8)
        let scene = try XCTUnwrap(SharedSceneCoding.scene(from: data))
        // Through the Mac's own storage as well.
        let stored = try JSONDecoder().decode(HomeScene.self, from: JSONEncoder().encode(scene))
        XCTAssertEqual(stored, scene)
        XCTAssertEqual(try json(coding.data(stored)), try json(data))
        XCTAssertEqual(coding.data(stored), coding.data(scene), "stable bytes")
        XCTAssertEqual(scene.steps.map(\.deviceId).prefix(4), [fan.id, curtain.id, fan.id, "kef:000000000001"])
        XCTAssertEqual(scene.steps[3].action, .input("analog"))
        XCTAssertEqual(scene.steps[6].waitSeconds, 5)
        XCTAssertEqual(scene.steps[7].action, .level(40))
        XCTAssertEqual(scene.steps.map(controller.canRun), [true, true, true, true, true, true, true, true, false, false, false])
    }

    func testAMacSceneComesBackAndUsesTheSharedForm() throws {
        let scene = HomeScene(name: "Morning", phrases: ["wake up"], steps: [
            SceneStep(deviceId: curtain.id, action: .cover(.open)),
            SceneStep(deviceId: fan.id, action: .fanSpeed(3)),
            SceneStep(deviceId: light.id, action: .level(20)),
            SceneStep(deviceId: SceneStep.groupTarget("Study Room"), action: .power(true)),
            SceneStep(deviceId: "unknown-device", action: .mode("sleep")),
        ], triggers: [SceneTrigger(hour: 7, minute: 30, weekdays: [6, 2, 4])])
        let data = try XCTUnwrap(coding.data(scene))
        let steps = try XCTUnwrap(try json(data)["steps"]?.arrayValue)
        XCTAssertEqual(steps[0]["action"], .object(["kind": .string("datapoint"), "dpId": .string("1"), "value": .string("open")]))
        XCTAssertEqual(steps[1]["action"]?["kind"], .string("datapoint"))
        XCTAssertEqual(steps[2]["targetKey"], .string("mac:" + light.id))
        XCTAssertEqual(steps[3]["targetKey"], .string("briturn:study room"))
        XCTAssertEqual(steps[4]["action"]?["kind"], .string("mac"))

        let back = try XCTUnwrap(SharedSceneCoding.scene(from: data))
        XCTAssertEqual(back.phrases, scene.phrases)
        XCTAssertEqual(back.triggers, scene.triggers)
        XCTAssertEqual(back.steps.map(controller.shownAction), scene.steps.map(\.action), "shown in the Mac's own words")
        XCTAssertEqual(controller.sceneMenuTarget(back.steps[3].deviceId), scene.steps[3].deviceId)
        XCTAssertEqual(coding.data(back), data)
    }

    func testDatapointIsCheckedAgainstTheSpec() {
        let profile = ControlFixtures.profile(curtain, dps: ["1": .string("stop")])
        XCTAssertEqual(CapabilityMap.plan(.datapoint(dpId: "1", value: .string("open")), for: profile), .success(.tuya(dpId: "1", value: .string("open"))))
        XCTAssertEqual(CapabilityMap.plan(.datapoint(dpId: "1", value: .string("fly")), for: profile),
                       .failure(.unknownMode("fly", options: ["open", "stop", "close"])))
        XCTAssertEqual(CapabilityMap.plan(.datapoint(dpId: "2", value: .number(101)), for: profile), .failure(.outOfRange(.datapoint, lower: 0, upper: 100)))
        XCTAssertEqual(CapabilityMap.plan(.datapoint(dpId: "2", value: .bool(true)), for: profile), .failure(.unsupported(.datapoint)))
        XCTAssertEqual(CapabilityMap.plan(.datapoint(dpId: "99", value: .bool(true)), for: profile), .failure(.unsupported(.datapoint)))
        XCTAssertFalse(CapabilityMap.supported(for: profile).contains(.datapoint))
    }

    func testRunWritesDatapointsAndReportsWhatTheMacCannotDo() async throws {
        let scene = HomeScene(name: "Mixed", steps: [
            SceneStep(deviceId: curtain.id, action: .datapoint(dpId: "1", value: .string("open"))),
            SceneStep(deviceId: fan.id, action: .kept(.object(["kind": .string("dance")]))),
            SceneStep(deviceId: SharedSceneCoding.deviceId("room:tuya:Study"), action: .power(false)),
        ])
        let outcomes = await SceneRunner(executor: controller).run(scene, origin: .text).outcomes
        XCTAssertEqual(outcomes.map(\.status.wasSent), [true, false, false])
        XCTAssertEqual(outcomes[1].status, .failed(.cannotDo))
        XCTAssertEqual(outcomes[2].status, .failed(.cannotDo))
        XCTAssertEqual(outcomes[2].deviceName, "Study")
        XCTAssertEqual(bridge.writes.count, 1)
        XCTAssertEqual((bridge.writes.first?["dps"] as? [String: Any])?["1"] as? String, "open")
    }

    func testStoreRecordsEditsButNotSyncedChanges() throws {
        let ledger = SyncLedger(defaults: defaults)
        let store = SceneStore(defaults: defaults, announceDelay: 0, ledger: ledger, coding: coding)
        let mine = store.add(HomeScene(name: "Mine", steps: [SceneStep(deviceId: curtain.id, action: .cover(.open))]))
        XCTAssertEqual(ledger.document.scenes[mine.id.uuidString]?.value, coding.data(mine))

        let incoming = try XCTUnwrap(SharedSceneCoding.scene(from: Data(phoneScene.utf8)))
        let same = try XCTUnwrap(coding.data(mine))
        store.applySynced([(mine.id, same), (incoming.id, Data(phoneScene.utf8))], deleted: [])
        XCTAssertEqual(store.scenes, [mine, incoming], "an equal scene keeps the Mac's own form")
        XCTAssertNil(ledger.document.scenes[incoming.id.uuidString], "a synced scene is not the user's edit here")

        store.update(incoming)
        XCTAssertNil(ledger.document.scenes[incoming.id.uuidString], "saving without a change is not an edit")
        store.applySynced([], deleted: [mine.id])
        XCTAssertEqual(store.scenes, [incoming])
        store.delete(id: incoming.id)
        let record = try XCTUnwrap(ledger.document.scenes[incoming.id.uuidString])
        XCTAssertNil(record.value, "a deletion is recorded")
    }

    func testAskBeforeRunningIsSharedOnlyWhenOnAndSurvivesEdits() throws {
        var scene = try XCTUnwrap(SharedSceneCoding.scene(from: Data(phoneScene.utf8)))
        let before = coding.data(scene)
        XCTAssertFalse(scene.asksFirst)

        scene.asksFirst = true
        let shared = try XCTUnwrap(coding.data(scene))
        XCTAssertEqual(try json(shared)["asksFirst"]?.boolValue, true)
        XCTAssertEqual(SharedSceneCoding.scene(from: shared)?.asksFirst, true)
        XCTAssertTrue(try JSONDecoder().decode(HomeScene.self, from: JSONEncoder().encode(scene)).asksFirst)

        let assistant = AssistantCoordinator(controller: controller)
        assistant.scenes = SceneStore(defaults: defaults, announceDelay: 0)
        assistant.scenes?.add(scene)
        var edit = SceneEdit()
        edit.rename = "Office"
        _ = assistant.sceneAssistant.stageUpdate(scene, edit: edit)
        guard case .save(let updated, _)? = assistant.sceneAssistant.staged else { return XCTFail("nothing staged") }
        XCTAssertTrue(updated.asksFirst)

        scene.asksFirst = false
        XCTAssertEqual(coding.data(scene), before, "off leaves no trace, so the scene never looks edited")
    }

    func testAssistantEditKeepsWhatTheMacCannotUse() throws {
        let store = SceneStore(defaults: defaults, announceDelay: 0)
        let assistant = AssistantCoordinator(controller: controller)
        assistant.scenes = store
        let scene = store.add(try XCTUnwrap(SharedSceneCoding.scene(from: Data(phoneScene.utf8))))
        let before = try XCTUnwrap(try json(coding.data(scene))["steps"]?.arrayValue)
        var edit = SceneEdit()
        edit.rename = "Office"
        guard case .success = assistant.sceneAssistant.stageUpdate(scene, edit: edit) else { return XCTFail("not staged") }
        guard case .save(let updated, _)? = assistant.sceneAssistant.staged else { return XCTFail("nothing staged") }
        XCTAssertEqual(updated.name, "Office")
        XCTAssertEqual(updated.sharedExtras, scene.sharedExtras)
        let after = try XCTUnwrap(try json(coding.data(updated))["steps"]?.arrayValue)
        // Every step, in order: also the speakers this Mac does not have.
        XCTAssertEqual(after.map { [$0["targetKey"], $0["action"]] }, before.map { [$0["targetKey"], $0["action"]] })

        edit.replaceAll = [.device(fan.id, .power(true))]
        guard case .success(let question) = assistant.sceneAssistant.stageUpdate(scene, edit: edit) else { return XCTFail("not staged") }
        XCTAssertTrue(question.contains("removes 3 steps only your iPhone or iPad can run"), question)
    }

    func testASceneStoredBeforeSyncStillDecodes() throws {
        let legacy = #"[{"id":"00000000-0000-0000-0000-0000000000A1","name":"Old","phrases":[],"steps":[]}]"#
        let scenes = try JSONDecoder().decode([HomeScene].self, from: Data(legacy.utf8))
        XCTAssertEqual(scenes.first?.sharedExtras, [:])
    }
}
