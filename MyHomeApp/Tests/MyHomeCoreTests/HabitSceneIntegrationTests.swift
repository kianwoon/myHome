// baseline-guard:allow new test file, no prior baseline
import Foundation
import XCTest
@testable import MyHomeCore

/// Bridge that echoes writes back as confirmed.
private final class EchoBridge: BridgeSending, @unchecked Sendable {
    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        ["ok": true, "dps": payload["dps"] as Any]
    }
}

/// Habit learning meets smart scenes: exclusions, dashboard recording, suggestion cards and the voice tools.
@MainActor
final class HabitSceneIntegrationTests: XCTestCase {
    private let fan = ControlFixtures.device("fan-study", name: "Study Fan", category: "fs", room: "Study room", spec: ControlFixtures.fanSpec)
    private let lamp = ControlFixtures.device("lamp-desk", name: "Desk Lamp", category: "dj", room: "Study room", spec: ControlFixtures.lightSpec)
    private let tails = ["8e6d", "931d", "84f1"]
    private var lights: [Device] {
        tails.map { ControlFixtures.device("briturn-aabbccdd\($0)", name: "hall", category: "briturn", group: "hall") }
    }

    private var store: DeviceStore!
    private var controller: DeviceController!
    private var log: CommandLog!
    private var scenes: SceneStore!
    private var assistant: SceneAssistant!

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    override func setUp() {
        super.setUp()
        let defaults = UserDefaults(suiteName: "HabitSceneIntegration-\(UUID())")!
        store = DeviceStore(bridge: EchoBridge(), defaults: defaults, reachConfig: TestReach.config)
        store.setRosterForTest([fan, lamp] + lights)
        store.applyStatus(fan.id, decoded: ["1": .bool(false), "3": .number(2)])
        store.applyStatus(lamp.id, decoded: ["1": .bool(false), "2": .number(300)])
        controller = DeviceController(store: store, config: ControlConfig(verifyTimeout: 0.2, confirmationDeviceThreshold: 20,
                                                                         retry: WriteRetryPolicy(maxRetries: 0, backoff: 0.01, minRemaining: 0)))
        log = CommandLog(fileURL: nil)
        controller.habitRecorder = HabitRecorder(log: log)
        scenes = SceneStore(defaults: defaults, announceDelay: 0)
        assistant = SceneAssistant(controller: controller)
        assistant.store = scenes
    }

    private func candidate(_ actions: [(String, DeviceCommand)], hour: Int = 9, minute: Int = 10) -> HabitCandidate {
        HabitCandidate(actions: actions.map { HabitAction(targetId: $0.0, command: $0.1) }, occurrences: 4,
                       typicalTime: HabitTime(hour: hour, minute: minute), dayPattern: .weekdays, confidence: 1)
    }

    // MARK: Exclusions

    func testSceneRunAddsNothingToTheLog() async {
        let scene = HomeScene(name: "Study", steps: [SceneStep(deviceId: fan.id, action: .power(true)),
                                                     SceneStep(deviceId: lamp.id, action: .power(true))])
        let result = await SceneRunner(controller: controller).run(scene, origin: .voice)
        XCTAssertTrue(result.anySent, "the scene really ran")
        XCTAssertTrue(log.entries.isEmpty, "a scene run is not a new habit: \(log.entries)")
        _ = await controller.perform(.power(false), on: DeviceQuery(ids: [fan.id]), origin: .voice)
        XCTAssertEqual(log.entries.count, 1, "a hand-sent command still is")
    }

    func testUndoAddsNothingToTheLog() async {
        let tools = HousekeeperTools(controller: controller, notes: HouseholdNotes(fileURL: nil))
        let handle = tools.handles.handle(for: fan.id) ?? fan.id
        let set = AgentToolCall(id: "1", name: "set", arguments: ["handles": .array([.string(handle)]), "action": .string("power_on")])
        _ = await tools.execute(set)
        XCTAssertEqual(store.power(for: fan), true)
        XCTAssertEqual(log.entries.count, 1, "the set itself is the household's command")
        _ = await tools.execute(AgentToolCall(id: "2", name: "undo_last", arguments: [:]))
        XCTAssertEqual(store.power(for: fan), false, "the undo really ran")
        XCTAssertEqual(log.entries.count, 1, "putting things back is not a habit")
    }

    // MARK: Dashboard recording

    func testDashboardHelperRecordsOnceAsDashboardAndControllerWritesAreNotDoubled() async {
        let wrote = await store.toggle(fan, to: true)
        XCTAssertTrue(wrote, "toggle reports a successful write")
        XCTAssertTrue(log.entries.isEmpty, "the store alone records nothing")
        controller.recordDashboard(.power(true), device: fan)
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(log.entries.first?.origin, .dashboard)
        XCTAssertEqual(log.entries.first?.deviceId, fan.id)
        XCTAssertEqual(log.entries.first?.command, .power(true))

        // A controller-driven write (voice, the KEF / Cast cards) records itself exactly once.
        _ = await controller.perform(.power(false), on: DeviceQuery(ids: [fan.id]), origin: .dashboard, confirmed: true)
        XCTAssertEqual(log.entries.count, 2)
        XCTAssertEqual(log.entries.map(\.deviceId), [fan.id, fan.id])
    }

    func testDashboardGroupAndSemanticDpRecording() {
        controller.recordDashboard(.level(40), group: "hall")
        XCTAssertEqual(log.entries.last?.deviceId, SceneStep.groupTarget("hall"))
        XCTAssertEqual(log.entries.last?.command, .level(40))

        controller.recordDashboardDps(fan, dpId: CapabilityMap.Tuya.powerDp, code: "switch", value: .bool(true))
        XCTAssertEqual(log.entries.last?.command, .power(true))
        controller.recordDashboardDps(fan, dpId: "5", code: "work_mode", value: .string("sleep"))
        XCTAssertEqual(log.entries.last?.command, .mode("sleep"))
        let before = log.entries.count
        controller.recordDashboardDps(fan, dpId: "9", code: "oscillation", value: .bool(true))
        XCTAssertEqual(log.entries.count, before, "a dp with no semantic command is not a habit")

        controller.recordDashboardLevel(lamp, dpId: "2", raw: 505)
        XCTAssertEqual(log.entries.last?.command, .level(50), "raw brightness is stored as the percent a level command uses")
        XCTAssertTrue(log.entries.allSatisfy { $0.origin == .dashboard })
    }

    // MARK: Suggestion -> draft -> scene

    func testSuggestionDraftKeepsGroupTargetsAndListsUnsupported() {
        let routine = candidate([(SceneStep.groupTarget("hall"), .power(true)), (fan.id, .power(true)),
                                 (lamp.id, .color(RGB(red: 255, green: 0, blue: 0)))])
        let draft = assistant.draft(for: routine, name: "Morning")
        XCTAssertEqual(draft.steps.map(\.deviceId), [SceneStep.groupTarget("hall"), fan.id])
        XCTAssertEqual(draft.unsupported.count, 1, "the colour step cannot be saved and is listed, not dropped")
        let summary = assistant.summary(for: routine)
        XCTAssertTrue(summary.hasPrefix("You often do this around 09:10 on weekdays: "), summary)
        XCTAssertTrue(summary.contains("(not saved: "), summary)

        XCTAssertNil(assistant.saveSuggestion(routine, named: "Morning"))
        XCTAssertEqual(scenes.scenes.first?.steps.map(\.deviceId), [SceneStep.groupTarget("hall"), fan.id])
    }

    func testSuggestedNameUsesTimeOfDayAndSharedRoomAndNeverClashes() {
        let routine = candidate([(fan.id, .power(true)), (lamp.id, .power(true))])
        XCTAssertEqual(assistant.suggestedName(for: routine), "Morning study room")
        XCTAssertEqual(assistant.suggestedName(for: candidate([(fan.id, .power(true)), (lamp.id, .power(true))], hour: 22)), "Night study room")
        XCTAssertNil(assistant.saveSuggestion(routine, named: assistant.suggestedName(for: routine)))
        XCTAssertEqual(assistant.suggestedName(for: routine), "Morning study room routine", "a taken name is not prefilled when a free one exists")
        XCTAssertNotNil(assistant.saveSuggestion(routine, named: "yes"), "validated like every other save")
        XCTAssertNotNil(assistant.saveSuggestion(routine, named: "Morning study room"), "a duplicate name is refused")
    }

    // MARK: Advisor + voice

    private func advisorWithRoutine() async throws -> HabitAdvisor {
        let monday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2))!
        let clock = calendar.date(byAdding: .day, value: 5, to: monday)!
        let history = CommandLog(fileURL: nil, clock: { clock })
        for day in 0..<4 {
            let start = calendar.date(byAdding: DateComponents(day: day, hour: 9), to: monday)!
            history.append(LoggedCommand(deviceId: fan.id, command: .power(true), origin: .voice, timestamp: start))
            history.append(LoggedCommand(deviceId: lamp.id, command: .power(true), origin: .voice, timestamp: start.addingTimeInterval(60)))
        }
        let advisor = HabitAdvisor(log: history, dismissals: HabitDismissals(fileURL: nil),
                                   config: { HabitConfig(calendar: self.calendar) },
                                   sceneSets: { [weak self] in (self?.scenes.scenes ?? []).map { $0.steps.compactMap { step in step.action.command.map { (step.deviceId, $0) } } } },
                                   isEnabled: { true }, debounce: 0.05, maxSuggestions: 5, mineAtLaunch: false)
        await advisor.refresh()
        return advisor
    }

    func testSavingASuggestionThenAcceptRemovesItAndItStaysGone() async throws {
        let advisor = try await advisorWithRoutine()
        let routine = try XCTUnwrap(advisor.suggestions.first)
        XCTAssertNil(assistant.saveSuggestion(routine, named: assistant.suggestedName(for: routine)))
        advisor.accept(routine)
        XCTAssertTrue(advisor.suggestions.isEmpty)
        await advisor.refresh()
        XCTAssertTrue(advisor.suggestions.isEmpty, "the saved scene now covers the routine")
        XCTAssertFalse(assistant.hasPending, "a suggestion never opens a question")
    }

    /// Logs `days` weekday mornings of the same commands (all `targets` get `.power(true)`, a minute apart) and mines them.
    private func advisor(mining actions: [(String, DeviceCommand)]) async -> HabitAdvisor {
        let monday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2))!
        let clock = calendar.date(byAdding: .day, value: 5, to: monday)!
        let history = CommandLog(fileURL: nil, clock: { clock })
        for day in 0..<4 {
            let start = calendar.date(byAdding: DateComponents(day: day, hour: 9), to: monday)!
            for (index, action) in actions.enumerated() {
                history.append(LoggedCommand(deviceId: action.0, command: action.1, origin: .voice, timestamp: start.addingTimeInterval(Double(index) * 20)))
            }
        }
        let advisor = HabitAdvisor(log: history, dismissals: HabitDismissals(fileURL: nil),
                                   config: { HabitConfig(calendar: self.calendar) },
                                   sceneSets: { [weak self] in (self?.scenes.scenes ?? []).map { $0.steps.compactMap { step in step.action.command.map { (step.deviceId, $0) } } } },
                                   isEnabled: { true }, debounce: 0.05, maxSuggestions: 5, mineAtLaunch: false)
        await advisor.refresh()
        return advisor
    }

    func testPartiallySavedAndGroupCollapsedRoutinesStayGoneAfterSaving() async throws {
        // One step (a colour) cannot be saved: the saved scene is smaller than the routine.
        let partial = await advisor(mining: [(fan.id, .power(true)), (lamp.id, .power(true)), (lamp.id, .color(RGB(red: 255, green: 0, blue: 0)))])
        let routine = try XCTUnwrap(partial.suggestions.first)
        XCTAssertNil(assistant.saveSuggestion(routine, named: "Partial", advisor: partial))
        XCTAssertTrue(partial.suggestions.isEmpty)
        await partial.refresh()
        XCTAssertTrue(partial.suggestions.isEmpty, "a partly saved routine is not suggested again: \(partial.suggestions.map(\.id))")

        // Every light of a group, logged one by one (dashboard), collapses to one group step when saved.
        let grouped = await advisor(mining: [(fan.id, .power(false))] + lights.map { ($0.id, DeviceCommand.power(true)) })
        let second = try XCTUnwrap(grouped.suggestions.first)
        XCTAssertNil(assistant.saveSuggestion(second, named: "Hall and fan", advisor: grouped))
        XCTAssertTrue(scenes.scenes.last?.steps.contains { $0.deviceId == SceneStep.groupTarget("hall") } == true)
        XCTAssertTrue(grouped.suggestions.isEmpty)
        await grouped.refresh()
        XCTAssertTrue(grouped.suggestions.isEmpty, "a group-collapsed save still covers its routine: \(grouped.suggestions.map(\.id))")
    }

    func testListScenesShowsRoutinesAndCreateFromRoutineStagesTheUsualConfirm() async throws {
        let advisor = try await advisorWithRoutine()
        let tools = HousekeeperTools(controller: controller, notes: HouseholdNotes(fileURL: nil))
        tools.sceneAssistant = assistant
        tools.habitAdvisor = advisor

        guard case .result(let listing) = await tools.execute(AgentToolCall(id: "1", name: "list_scenes", arguments: [:])) else { return XCTFail("list_scenes failed") }
        XCTAssertTrue(listing.contains("Routines noticed (not saved):\n1. You often do this around 09:0"), listing)

        let create = AgentToolCall(id: "2", name: "create_scene", arguments: ["name": .string("Study morning"), "from_routine": .number(1)])
        guard case .confirmScene(let question) = await tools.execute(create) else { return XCTFail("expected a staged save") }
        XCTAssertTrue(question.contains("Study Fan on"), question)
        XCTAssertTrue(scenes.scenes.isEmpty, "staged only: nothing is saved before the household's yes")
        let reply = await assistant.confirm(origin: .voice)
        XCTAssertEqual(reply?.text, "Saved Study morning.")
        XCTAssertEqual(scenes.scenes.count, 1)
        await advisor.refresh()
        XCTAssertTrue(advisor.suggestions.isEmpty, "a routine saved by voice leaves the suggestions once the advisor re-mines")

        let missing = AgentToolCall(id: "3", name: "create_scene", arguments: ["name": .string("Other"), "from_routine": .number(7)])
        if case .error = await tools.execute(missing) {} else { XCTFail("an unknown routine number is an error") }
    }
}
