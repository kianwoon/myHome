import BriturnCloud
import Foundation
import HomeSync
import XCTest
@testable import MyHomeCore

private final class WriteLogBridge: BridgeSending, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    /// Ids of the Tuya devices written to.
    var written: Set<String> { lock.lock(); defer { lock.unlock() }; return Set(log) }
    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        if payload["dps"] != nil, let id = payload["id"] as? String { lock.lock(); log.append(id); lock.unlock() }
        return ["ok": true, "dps": payload["dps"] as Any]
    }
}

/// What the user set to Keep on (on the iPhone or iPad) stays on when the Mac turns a room or everything off.
@MainActor
final class MacKeepOnTests: XCTestCase {
    private let router = ControlFixtures.device("bf0000000000router", name: "Internet", category: "cz", room: "Study")
    private let fan = ControlFixtures.device("bf00000000000fan1", name: "Study Fan", category: "fs", room: "Study", spec: ControlFixtures.fanSpec)
    private let heater = ControlFixtures.device("bf0000000000heater", name: "Towel Rail", category: "cz", room: "Attic")
    private let grouped = ControlFixtures.device("briturn-aabbccdd0001", name: "Front A", category: "briturn", room: "Hall", group: " Hall Front ")
    private let lone = ControlFixtures.device("briturn-aabbccdd0002", name: "Porch", category: "briturn", room: "Hall")
    private var bridge: WriteLogBridge!
    private var controller: DeviceController!

    override func setUp() {
        super.setUp()
        bridge = WriteLogBridge()
        let store = DeviceStore(bridge: bridge, defaults: UserDefaults(suiteName: "MacKeepOnTests-\(UUID())")!, reachConfig: TestReach.config)
        store.setRosterForTest([router, fan, heater, grouped, lone])
        for device in [router, fan, heater] { store.applyStatus(device.id, decoded: ["1": .bool(true)]) }
        controller = DeviceController(store: store, config: ControlConfig(verifyTimeout: 0.2, confirmationDeviceThreshold: 10,
                                                                         retry: WriteRetryPolicy(maxRetries: 0, backoff: 0.01, minRemaining: 0)))
        controller.keepOn = ["tuya:" + router.id]
    }

    private func off(_ text: String, confirmed: Bool = false) async -> CommandResult {
        await controller.perform(.power(false), on: DeviceQuery(text: text), origin: .text, confirmed: confirmed)
    }

    func testARoomOffLeavesAKeptDeviceOnAndSaysSo() async {
        let result = await off("everything in the study")
        XCTAssertEqual(bridge.written, [fan.id])
        XCTAssertEqual(result.spokenSummary, "Turned off 1 of 2 devices in Study; Internet is set to Keep on.")
    }

    func testTheQuestionBeforeABigOffDoesNotCountAKeptDevice() async throws {
        controller.config.confirmationDeviceThreshold = 1
        let asked = await off("everything in the study")
        XCTAssertEqual(asked.spokenSummary, "Turn off Study Fan? (Internet is set to Keep on.)")
        _ = await controller.perform(try XCTUnwrap(asked.pendingRequest))
        XCTAssertEqual(bridge.written, [fan.id])
    }

    func testEverythingInARoomWithOnlyAKeptDevice() async {
        controller.keepOn = ["tuya:" + heater.id]
        let result = await off("everything in the attic")
        XCTAssertEqual(bridge.written, [])
        XCTAssertEqual(result.spokenSummary, "Couldn't turn off Towel Rail: is set to Keep on.")
    }

    func testADeviceNamedByTheUserOrASceneStillGoesOff() async {
        _ = await off("internet")
        XCTAssertEqual(bridge.written, [router.id])
        controller.keepOn.insert("tuya:" + fan.id)
        _ = await controller.executeSceneStep(.power(false), deviceId: fan.id, origin: .dashboard)
        XCTAssertEqual(bridge.written, [router.id, fan.id])
    }

    func testTurningEverythingOnIncludesAKeptDevice() async {
        _ = await controller.perform(.power(true), on: DeviceQuery(text: "everything in the study"), origin: .text)
        XCTAssertEqual(bridge.written, [router.id, fan.id])
    }

    /// A scene step on a light group runs with the group's ids: picked by the user, so all of them go off.
    func testTheDevicesOfASceneStepStillGoOff() async {
        controller.keepOn.insert("tuya:" + fan.id)
        _ = await controller.perform(.power(false), on: DeviceQuery(ids: [router.id, fan.id]), origin: .dashboard, confirmed: true)
        XCTAssertEqual(bridge.written, [router.id, fan.id])
    }

    /// "The fans" names no device, even when there is only one fan; "the fan" and a plural name do.
    func testAPluralThatMatchesOneDeviceIsNotAName() async {
        controller.keepOn = ["tuya:" + fan.id]
        _ = await off("the fans")
        XCTAssertEqual(bridge.written, [])
        _ = await off("the fan")
        XCTAssertEqual(bridge.written, [fan.id])
        let lights = ControlFixtures.device("bf000000000lights", name: "Desk Lights", category: "dj")
        let lamp = ControlFixtures.device("bf00000000000lamp", name: "Desk Lamp", category: "dj")
        XCTAssertEqual(DeviceResolver(devices: [lights, lamp, fan]).resolve(DeviceQuery(text: "the desk lights")), .single(lights))
    }

    /// "The study lights" means all of them, not the plug that is called "Study light".
    func testAPluralIsNotTheNameOfADeviceInTheSingular() {
        let plug = ControlFixtures.device("bf00000000000plug", name: "Study light", category: "cz", room: "Study")
        let lamp = ControlFixtures.device("bf00000000000lamp", name: "Ceiling", category: "dj", room: "Study")
        let resolver = DeviceResolver(devices: [plug, lamp])
        XCTAssertEqual(Set(resolver.resolve(DeviceQuery(text: "the study lights")).devices.map(\.id)), [plug.id, lamp.id])
        XCTAssertEqual(resolver.resolve(DeviceQuery(text: "the study light")), .single(plug))
    }

    func testAWordThatOnlyPartlyNamesADeviceIsNotItsName() {
        let lamps = ["A", "B"].map { ControlFixtures.device("bf000000000lamp\($0)", name: "Lamp \($0)", category: "dj") }
        XCTAssertTrue(DeviceResolver(devices: lamps).resolve(DeviceQuery(text: "the lamp")).isAmbiguous)
        let ceiling = ControlFixtures.device("bf00000000ceiling", name: "Ceiling", category: "dj", room: "Study")
        for room in ["Study", ""] {
            let lights = [ControlFixtures.device("bf000000000light2", name: "Study Lights", category: "dj", room: room), ceiling]
            for text in ["the lights", "the study lights"] {
                XCTAssertEqual(DeviceResolver(devices: lights).resolve(DeviceQuery(text: text)).devices.count, 2, "\(text), room \(room)")
            }
        }
        let named = ControlFixtures.device("bf000000000light1", name: "Lights", category: "dj")
        XCTAssertEqual(DeviceResolver(devices: [named, lamps[0]]).resolve(DeviceQuery(text: "the lights")).devices.count, 2)
    }

    /// "The attic" names the room, not the one device in it.
    func testARoomsNameDoesNotNameItsOnlyDevice() async {
        controller.keepOn = ["tuya:" + heater.id]
        _ = await controller.perform(.power(false), on: DeviceQuery(text: "", room: "attic"), origin: .text)
        _ = await off("the attic")
        XCTAssertEqual(bridge.written, [])
        _ = await off("the towel rail")
        XCTAssertEqual(bridge.written, [heater.id])
    }

    func testTheVoiceSaysWhatStaysOn() async {
        let some = AssistantReply(kind: .executed, text: "", result: await off("everything in the study"), source: "")
        XCTAssertEqual(some.spokenText, "Done, but Internet is set to Keep on.")
        controller.keepOn = ["tuya:" + router.id, "tuya:" + fan.id]
        let none = AssistantReply(kind: .executed, text: "", result: await off("everything in the study"), source: "")
        XCTAssertEqual(none.spokenText, "Internet and Study Fan are set to Keep on.")
    }

    /// A room off said while "Which one?" is open is a new command, not the answer.
    func testARoomOffIsNotTheAnswerToAnOpenQuestion() async {
        let other = ControlFixtures.device("bf00000000000fan2", name: "Hall Fan", category: "fs", room: "Hall", spec: ControlFixtures.fanSpec)
        controller.store.setRosterForTest([router, fan, other])
        for device in [router, fan, other] { controller.store.applyStatus(device.id, decoded: ["1": .bool(true)]) }
        controller.keepOn = ["tuya:" + fan.id]
        let assistant = AssistantCoordinator(controller: controller)
        _ = await assistant.handle("turn on the fan", origin: .text)
        XCTAssertNotNil(assistant.pendingChoice)
        _ = await assistant.handle("turn off everything in the study", origin: .text)
        XCTAssertEqual(bridge.written, [router.id])
    }

    private func housekeeper() -> HousekeeperTools { HousekeeperTools(controller: controller, notes: HouseholdNotes(fileURL: nil)) }

    private func set(_ devices: [Device], _ action: String, with tools: HousekeeperTools) async -> HousekeeperTools.Outcome {
        let handles = devices.compactMap { tools.handles.handle(for: $0.id) }.map(JSONValue.string)
        return await tools.execute(AgentToolCall(id: "1", name: "set", arguments: ["handles": .array(handles), "action": .string(action)]))
    }

    /// The housekeeper may send "everything" as one device at a time. A kept plug is refused without a question.
    func testTheHousekeepersChoiceOfOneDeviceLeavesAKeptOneOn() async {
        guard case .result(let text) = await set([router], "power_off", with: housekeeper()) else { return XCTFail("asked about a device it will not switch") }
        XCTAssertTrue(text.contains("REFUSED"), text)
        XCTAssertEqual(bridge.written, [])
    }

    func testTheHousekeepersQuestionLeavesOutAKeptDevice() async {
        guard case .needsConfirmation(_, let question) = await set([router, heater], "power_off", with: housekeeper()) else { return XCTFail("no question") }
        XCTAssertTrue(question.contains("Towel Rail"), question)
        XCTAssertFalse(question.contains("Internet"), question)
    }

    /// Undo never touches a device the housekeeper was not allowed to switch.
    func testUndoLeavesARefusedDeviceAlone() async {
        controller.store.applyStatus(router.id, decoded: ["1": .bool(false)])
        let tools = housekeeper()
        _ = await set([router], "power_off", with: tools)
        controller.store.applyStatus(router.id, decoded: ["1": .bool(true)])
        _ = await tools.execute(AgentToolCall(id: "2", name: "undo_last", arguments: [:]))
        XCTAssertEqual(bridge.written, [])
    }

    func testUndoingAnOnTurnsAKeptDeviceOffAgain() async {
        controller.keepOn = ["tuya:" + fan.id]
        controller.store.applyStatus(fan.id, decoded: ["1": .bool(false)])
        let tools = housekeeper()
        _ = await set([fan], "power_on", with: tools)
        XCTAssertEqual(controller.store.power(for: fan), true)
        _ = await set([fan], "power_off", with: tools) // Refused, so "undo" still means the turning on.
        _ = await tools.execute(AgentToolCall(id: "2", name: "undo_last", arguments: [:]))
        XCTAssertEqual(controller.store.power(for: fan), false)
    }

    private final class FixedPlanner: NaturalLanguagePlanner {
        let isAvailable = true
        let unavailableReason: String? = nil
        let steps: [ProposedStep]
        init(_ steps: [ProposedStep]) { self.steps = steps }
        func plan(_ utterance: String, devices: [DeviceSummary]) async throws -> ProposedPlan { ProposedPlan(steps: steps, summary: "") }
    }

    func testAPlanLeavesOutAKeptDeviceAndNamesIt() async {
        let planner = FixedPlanner([router, heater].map { ProposedStep(deviceIDs: [$0.id], command: .power(false)) })
        let assistant = AssistantCoordinator(controller: controller, planner: planner)
        let asked = await assistant.handle("we are going on holiday", origin: .text)
        XCTAssertEqual(asked.text, "Plan: Turn off Towel Rail. Internet is set to Keep on. Go ahead?")
        _ = await assistant.handle("yes", origin: .text)
        XCTAssertEqual(bridge.written, [heater.id])
    }

    func testAPlanOfOnlyAKeptDeviceAsksNothing() async {
        let assistant = AssistantCoordinator(controller: controller, planner: FixedPlanner([ProposedStep(deviceIDs: [router.id], command: .power(false))]))
        let reply = await assistant.handle("we are going on holiday", origin: .text)
        XCTAssertEqual(reply.text, "Internet is set to Keep on.")
        XCTAssertFalse(assistant.hasPendingConfirmation)
    }

    private func kept(_ devices: [Device]) -> [Device] { controller.keepOnSelection(devices, devices: { [$0] }).kept }

    /// The iPhone keys a light by its group, trimmed and in lower case, and a lone light by its own name.
    func testItemsAreMatchedByTheIPhonesNames() throws {
        controller.keepOn = ["briturn:hall front"]
        XCTAssertEqual(kept([grouped, lone]), [grouped])
        controller.keepOn = ["briturn:porch"]
        XCTAssertEqual(kept([grouped, lone]), [lone])
        let speaker = ControlFixtures.device("kef:000000000001", name: "LS Speaker", category: "kef")
        controller.keepOn = ["speaker:kef:000000000001"]
        XCTAssertEqual(kept([speaker, lone]), [speaker])
        // A group only this Mac knows does not count once the cloud lists the light without one.
        controller.store.briturnCloudDevices[grouped.id] = try BriturnCloudDevice(
            json: ["deviceId": 1, "entityType": "TCP_WF", "productId": 95, "macAddress": "aabbccdd0001", "name": "Front A"], homeID: 1)
        controller.keepOn = ["briturn:front a"]
        XCTAssertEqual(kept([grouped, lone]), [grouped])
    }

    /// Brightness 0 switches a light off; on a fan it is only the lowest speed.
    func testBrightnessZeroCountsAsAnOffForALight() {
        controller.keepOn = ["briturn:porch", "tuya:" + fan.id]
        func ids(_ level: Int) -> Set<String> {
            controller.keptOnIDs([lone, fan], for: CommandRequest(resolution: .set([lone, fan], scope: .all), command: .level(level), origin: .voice))
        }
        XCTAssertEqual(ids(0), [lone.id])
        XCTAssertEqual(ids(1), [])
    }

    /// The list counts from launch, follows each sync, and is never reported as the Mac's own.
    func testTheListComesFromTheSync() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "MacKeepOnTests-\(UUID())"))
        let ledger = SyncLedger(defaults: defaults)
        ledger.noteKeepOn("tuya:a", on: true)
        let stores = SceneSyncStores(scenes: SceneStore(defaults: defaults, ledger: ledger), controller: controller, ledger: ledger)
        XCTAssertEqual(controller.keepOn, ["tuya:a"])
        let at = Date()
        stores.applySynced(SyncDocument(keepOn: ["tuya:a": SyncRecord(value: false, modifiedAt: at, deviceID: "phone"),
                                                 "tuya:b": SyncRecord(value: true, modifiedAt: at, deviceID: "phone")]))
        XCTAssertEqual(controller.keepOn, ["tuya:b"])
        XCTAssertEqual(stores.syncState().keepOn, [])
    }
}
