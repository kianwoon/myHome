// baseline-guard:allow new test file, no prior baseline
import Foundation
import XCTest
@testable import MyHomeCore

private final class EchoBridge: BridgeSending, @unchecked Sendable {
    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        ["ok": true, "dps": payload["dps"] as Any]
    }
}

/// Records what the scheduler's runs reach the control layer with.
@MainActor
private final class FakeExecutor: SceneStepExecuting {
    var origins: [CommandOrigin] = []
    var devices: [String] = []
    var sceneParallelDevices: Int { 2 }
    func executeSceneStep(_ command: DeviceCommand, deviceId: String, origin: CommandOrigin) async -> SceneStepReport {
        origins.append(origin)
        devices.append(deviceId)
        return SceneStepReport(status: .done, deviceName: deviceId)
    }
    func sceneDeviceName(_ deviceId: String) -> String? { deviceId }
}

/// A movable clock and a timer that only records what was armed.
@MainActor
private final class FakeTime {
    var now: Date
    var timeZone: TimeZone
    var armed: (date: Date, fire: @MainActor () -> Void)?
    var cancels = 0
    var arms = 0

    init(now: Date, timeZone: TimeZone) {
        self.now = now
        self.timeZone = timeZone
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    func timer(_ date: Date, _ tolerance: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> () -> Void {
        armed = (date, fire)
        arms += 1
        return { [weak self] in self?.cancels += 1; self?.armed = nil }
    }
}

private func tzone(_ name: String) -> TimeZone { TimeZone(identifier: name)! }

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0, in tz: TimeZone) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = tz
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

private func calendar(_ tz: TimeZone) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = tz
    return calendar
}

// MARK: - Model

@MainActor
final class SceneTriggerModelTests: XCTestCase {
    func testTriggerRoundTripsAndNormalises() throws {
        let trigger = SceneTrigger(hour: 23, minute: 30, weekdays: [2, 3, 4], enabled: false)
        let decoded = try JSONDecoder().decode(SceneTrigger.self, from: JSONEncoder().encode(trigger))
        XCTAssertEqual(decoded, trigger)
        let clamped = SceneTrigger(hour: 99, minute: -4, weekdays: [0, 1, 9])
        XCTAssertEqual([clamped.hour, clamped.minute], [23, 0])
        XCTAssertEqual(clamped.weekdays, [1])
    }

    func testSummaryWording() {
        XCTAssertEqual(SceneTrigger(hour: 23, minute: 30).summary, "11:30 PM daily")
        XCTAssertEqual(SceneTrigger(hour: 9, minute: 10, weekdays: SceneTrigger.weekdayDays).summary, "9:10 AM weekdays")
        XCTAssertEqual(SceneTrigger(hour: 8, minute: 0, weekdays: SceneTrigger.weekendDays).summary, "Sat, Sun 8:00 AM")
        XCTAssertEqual(SceneTrigger(hour: 7, minute: 5, weekdays: [2, 4, 6]).summary, "Mon, Wed, Fri 7:05 AM")
        XCTAssertEqual(SceneTrigger(hour: 0, minute: 0).timeText, "12:00 AM")
        XCTAssertEqual(SceneTrigger(hour: 12, minute: 15).timeText, "12:15 PM")
    }

    func testParsingTimeAndDays() {
        XCTAssertEqual(SceneTrigger.parseTime("23:30")?.hour, 23)
        XCTAssertEqual(SceneTrigger.parseTime("9:05")?.minute, 5)
        XCTAssertNil(SceneTrigger.parseTime("24:00"))
        XCTAssertNil(SceneTrigger.parseTime("noon"))
        XCTAssertEqual(SceneTrigger.parseDays(["daily"]), SceneTrigger.allDays)
        XCTAssertEqual(SceneTrigger.parseDays(["Weekdays"]), SceneTrigger.weekdayDays)
        XCTAssertEqual(SceneTrigger.parseDays(["saturday", "Sun"]), [7, 1])
        XCTAssertNil(SceneTrigger.parseDays(["someday"]))
        XCTAssertNil(SceneTrigger.parseDays([]))
    }

    func testStoredScenesWithoutTriggersStillLoad() throws {
        // v1 (no cover, no triggers) and v2 (phrases, a cover step): the shapes older builds saved.
        let json = """
        [{"id":"7E1B6F0C-0000-4000-8000-000000000001","name":"Study","phrases":["focus"],
          "steps":[{"id":"7E1B6F0C-0000-4000-8000-000000000011","deviceId":"fan","action":{"power":{"_0":true}}}]},
         {"id":"7E1B6F0C-0000-4000-8000-000000000002","name":"Open up","phrases":[],
          "steps":[{"id":"7E1B6F0C-0000-4000-8000-000000000012","deviceId":"curtain","action":{"cover":{"_0":"open"}}}]}]
        """
        let defaults = UserDefaults(suiteName: "SceneTriggerLegacy-\(UUID())")!
        defaults.set(Data(json.utf8), forKey: AppSettings.scenesKey)
        let scenes = SceneStore.load(from: defaults)
        XCTAssertEqual(scenes.map(\.name), ["Study", "Open up"], "an older stored scene must not be dropped")
        XCTAssertTrue(scenes.allSatisfy { $0.triggers.isEmpty })
        XCTAssertEqual(scenes[0].phrases, ["focus"])
        // And a scene with triggers survives the round trip.
        var scene = scenes[0]
        scene.triggers = [SceneTrigger(hour: 6, minute: 45, weekdays: SceneTrigger.weekdayDays)]
        XCTAssertEqual(try JSONDecoder().decode(HomeScene.self, from: JSONEncoder().encode(scene)), scene)
    }

    func testNextOccurrenceHonoursTheWeekdayFilter() {
        let tz = tzone("America/New_York")
        let cal = calendar(tz)
        let trigger = SceneTrigger(hour: 9, minute: 10, weekdays: SceneTrigger.weekdayDays)
        // Friday 2026-11-27 10:00 -> Monday 2026-11-30 09:10.
        XCTAssertEqual(trigger.nextOccurrence(after: date(2026, 11, 27, 10, 0, in: tz), calendar: cal), date(2026, 11, 30, 9, 10, in: tz))
        // Monday 09:00 -> today 09:10; strictly after the occurrence -> Tuesday.
        XCTAssertEqual(trigger.nextOccurrence(after: date(2026, 11, 30, 9, 0, in: tz), calendar: cal), date(2026, 11, 30, 9, 10, in: tz))
        XCTAssertEqual(trigger.nextOccurrence(after: date(2026, 11, 30, 9, 10, in: tz), calendar: cal), date(2026, 12, 1, 9, 10, in: tz))
        let weekend = SceneTrigger(hour: 8, minute: 0, weekdays: SceneTrigger.weekendDays)
        XCTAssertEqual(weekend.nextOccurrence(after: date(2026, 11, 30, 10, 0, in: tz), calendar: cal), date(2026, 12, 5, 8, 0, in: tz))
        XCTAssertNil(SceneTrigger(hour: 8, minute: 0, weekdays: []).nextOccurrence(after: Date(), calendar: cal))
        XCTAssertNil(SceneTrigger(hour: 8, minute: 0, enabled: false).nextOccurrence(after: Date(), calendar: cal))
    }

    func testSpringForwardTimeThatDoesNotExistFiresAtTheNextValidTime() {
        let tz = tzone("America/New_York")   // 2026-03-08: 02:00 jumps to 03:00
        let cal = calendar(tz)
        let trigger = SceneTrigger(hour: 2, minute: 30)
        let next = trigger.nextOccurrence(after: date(2026, 3, 8, 0, 30, in: tz), calendar: cal)
        let parts = next.map { cal.dateComponents([.month, .day, .hour], from: $0) }
        XCTAssertEqual(parts?.month, 3)
        XCTAssertEqual(parts?.day, 8, "still that day, not skipped")
        XCTAssertEqual(parts?.hour, 3, "02:30 does not exist: the next valid time is used")
        // The day after it is back to 02:30.
        let after = trigger.nextOccurrence(after: next!, calendar: cal)
        XCTAssertEqual(after, date(2026, 3, 9, 2, 30, in: tz))
    }

    func testFallBackRepeatedHourFiresOncePerDay() {
        let tz = tzone("America/New_York")   // 2026-11-01: 01:00-02:00 happens twice
        let cal = calendar(tz)
        let trigger = SceneTrigger(hour: 1, minute: 30)
        let first = trigger.nextOccurrence(after: date(2026, 11, 1, 0, 0, in: tz), calendar: cal)!
        let second = trigger.nextOccurrence(after: first, calendar: cal)!
        XCTAssertEqual(cal.dateComponents([.day, .hour, .minute], from: second).day, 2, "the repeated 01:30 does not fire again")
        XCTAssertEqual(second, date(2026, 11, 2, 1, 30, in: tz))
    }

    func testTimezoneChangeMovesTheNextOccurrence() {
        let ny = tzone("America/New_York")
        let tokyo = tzone("Asia/Tokyo")
        let trigger = SceneTrigger(hour: 23, minute: 30)
        let instant = date(2026, 11, 30, 12, 0, in: ny)
        XCTAssertEqual(trigger.nextOccurrence(after: instant, calendar: calendar(ny)), date(2026, 11, 30, 23, 30, in: ny))
        // 12:00 in New York is 02:00 the next day in Tokyo.
        XCTAssertEqual(trigger.nextOccurrence(after: instant, calendar: calendar(tokyo)), date(2026, 12, 1, 23, 30, in: tokyo))
    }
}

// MARK: - Scheduler

@MainActor
final class SceneSchedulerTests: XCTestCase {
    private let tz = tzone("America/New_York")
    private var defaults: UserDefaults!
    private var suite: String!
    private var store: SceneStore!
    private var time: FakeTime!
    private var executor: FakeExecutor!
    private var config = SceneTriggerConfig(grace: 600, announce: false, timerSlack: 0.5)

    override func setUp() {
        super.setUp()
        suite = "SceneTrigger-\(UUID())"
        defaults = UserDefaults(suiteName: suite)!
        store = SceneStore(defaults: defaults, announceDelay: 0)
        time = FakeTime(now: date(2026, 11, 30, 23, 0, in: tz), timeZone: tz)
        executor = FakeExecutor()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func scheduler(store custom: SceneStore? = nil) -> SceneScheduler {
        let time = self.time!
        let config = self.config
        return SceneScheduler(store: custom ?? store, executor: executor, defaults: defaults,
                              now: { time.now }, calendar: { time.calendar }, config: { config },
                              makeTimer: { date, tolerance, fire in time.timer(date, tolerance, fire) })
    }

    @discardableResult
    private func addScene(_ name: String, device: String, hour: Int, minute: Int, days: Set<Int> = SceneTrigger.allDays, enabled: Bool = true) -> HomeScene {
        store.add(HomeScene(name: name, steps: [SceneStep(deviceId: device, action: .power(false))],
                            triggers: [SceneTrigger(hour: hour, minute: minute, weekdays: days, enabled: enabled)]))
    }

    private func fireTimer() async {
        let fire = time.armed?.fire
        fire?()
    }

    func testFiresADueSceneOnceWithTheScheduleOrigin() async {
        addScene("Good night", device: "lamp", hour: 23, minute: 30)
        let scheduler = scheduler()
        scheduler.start()
        XCTAssertEqual(scheduler.nextFire, date(2026, 11, 30, 23, 30, in: tz))
        XCTAssertEqual(time.armed?.date, date(2026, 11, 30, 23, 30, in: tz).addingTimeInterval(config.timerSlack))
        XCTAssertTrue(executor.devices.isEmpty)

        time.now = date(2026, 11, 30, 23, 30, 1, in: tz)
        await fireTimer()
        await scheduler.settle()
        XCTAssertEqual(executor.devices, ["lamp"])
        XCTAssertEqual(executor.origins, [.schedule])
        XCTAssertEqual(scheduler.lastRun?.text(calendar: time.calendar), "Good night ran at 11:30 PM — all done")
        XCTAssertEqual(scheduler.nextFire, date(2026, 12, 1, 23, 30, in: tz), "re-armed for the next day")

        // A wake, a clock change and a second timer fire right after: still one run.
        scheduler.systemDidWake()
        scheduler.clockDidChange()
        await fireTimer()
        await scheduler.settle()
        XCTAssertEqual(executor.devices.count, 1)
    }

    func testAScheduledRunNeverAsks() async {
        var scene = addScene("Good night", device: "lamp", hour: 23, minute: 30)
        scene.asksFirst = true
        store.update(scene)
        let scheduler = scheduler()
        scheduler.start()
        time.now = date(2026, 11, 30, 23, 30, 1, in: tz)
        await fireTimer()
        await scheduler.settle()
        XCTAssertEqual(executor.devices, ["lamp"])
    }

    func testRelaunchNeverDoubleFires() async {
        addScene("Good night", device: "lamp", hour: 23, minute: 30)
        let first = scheduler()
        first.start()
        time.now = date(2026, 11, 30, 23, 30, 2, in: tz)
        await fireTimer()
        await first.settle()
        XCTAssertEqual(executor.devices.count, 1)
        first.stop()

        // The app quits and relaunches inside the grace window: new store and scheduler, same defaults.
        time.now = date(2026, 11, 30, 23, 33, in: tz)
        let relaunched = scheduler(store: SceneStore(defaults: defaults, announceDelay: 0))
        relaunched.start()
        await relaunched.settle()
        XCTAssertEqual(executor.devices.count, 1, "the persisted last-fired occurrence stops a second run")
        XCTAssertEqual(relaunched.nextFire, date(2026, 12, 1, 23, 30, in: tz))
    }

    func testMissedWithinGraceRunsOnceAndBeyondGraceIsSkipped() async {
        addScene("Good night", device: "lamp", hour: 23, minute: 30)
        let before = scheduler()
        before.start()          // marks the trigger as seen at 23:00
        before.stop()

        // Asleep through 23:30, awake at 23:36: inside the 10 minute window.
        time.now = date(2026, 11, 30, 23, 36, in: tz)
        let awake = scheduler(store: SceneStore(defaults: defaults, announceDelay: 0))
        awake.start()
        await awake.settle()
        XCTAssertEqual(executor.devices, ["lamp"], "a missed trigger inside the grace window runs")
        awake.systemDidWake()
        await awake.settle()
        XCTAssertEqual(executor.devices.count, 1, "and only once")
        awake.stop()

        // Another day: wakes 45 minutes late, past the window.
        time.now = date(2026, 12, 1, 22, 0, in: tz)
        let evening = scheduler(store: SceneStore(defaults: defaults, announceDelay: 0))
        evening.start()
        evening.stop()
        time.now = date(2026, 12, 1, 23, 45, in: tz)
        let late = scheduler(store: SceneStore(defaults: defaults, announceDelay: 0))
        late.start()
        await late.settle()
        XCTAssertEqual(executor.devices.count, 1, "45 minutes late is skipped, not run")
        XCTAssertEqual(late.nextFire, date(2026, 12, 2, 23, 30, in: tz), "the next occurrence is still armed")
    }

    func testDisabledTriggerIsIgnored() async {
        addScene("Good night", device: "lamp", hour: 23, minute: 30, enabled: false)
        let scheduler = scheduler()
        scheduler.start()
        XCTAssertNil(scheduler.nextFire)
        XCTAssertNil(time.armed)
        time.now = date(2026, 11, 30, 23, 31, in: tz)
        scheduler.systemDidWake()
        await scheduler.settle()
        XCTAssertTrue(executor.devices.isEmpty)
    }

    func testDeletingASceneRearmsWithoutIt() async {
        let early = addScene("Early", device: "a", hour: 23, minute: 10)
        addScene("Late", device: "b", hour: 23, minute: 40)
        let scheduler = scheduler()
        scheduler.start()
        XCTAssertEqual(scheduler.nextFire, date(2026, 11, 30, 23, 10, in: tz))
        store.delete(id: early.id)
        XCTAssertEqual(scheduler.nextFire, date(2026, 11, 30, 23, 40, in: tz), "the deleted scene's time is no longer armed")
        XCTAssertEqual(time.armed?.date, date(2026, 11, 30, 23, 40, in: tz).addingTimeInterval(config.timerSlack))
        let remaining = store.scenes[0]
        store.delete(id: remaining.id)
        XCTAssertNil(scheduler.nextFire)
        XCTAssertNil(time.armed, "no scenes, no timer")
        time.now = date(2026, 11, 30, 23, 45, in: tz)
        scheduler.systemDidWake()
        await scheduler.settle()
        XCTAssertTrue(executor.devices.isEmpty)
    }

    func testRetimingATriggerDoesNotRunItForATimeThatAlreadyPassed() async {
        let scene = addScene("Good night", device: "lamp", hour: 23, minute: 50)
        let scheduler = scheduler()
        scheduler.start()
        // The editor moves it to 22:55, five minutes in the past, while the user is still editing.
        var edited = scene
        edited.triggers[0].hour = 22
        edited.triggers[0].minute = 55
        store.update(edited)
        await scheduler.settle()
        XCTAssertTrue(executor.devices.isEmpty, "a time moved into the past counts from now")
        XCTAssertEqual(scheduler.nextFire, date(2026, 12, 1, 22, 55, in: tz))
    }

    func testSeveralDueScenesRunInTimeOrder() async {
        addScene("Later", device: "late", hour: 23, minute: 28)
        addScene("Earlier", device: "early", hour: 23, minute: 25)
        addScene("Weekend only", device: "weekend", hour: 23, minute: 26, days: SceneTrigger.weekendDays)   // Monday: not due
        let scheduler = scheduler()
        scheduler.start()
        time.now = date(2026, 11, 30, 23, 31, in: tz)
        await fireTimer()
        await scheduler.settle()
        XCTAssertEqual(executor.devices, ["early", "late"])
    }

    func testTimezoneChangeRearmsInTheNewZone() async {
        addScene("Good night", device: "lamp", hour: 23, minute: 30)
        let scheduler = scheduler()
        scheduler.start()
        XCTAssertEqual(scheduler.nextFire, date(2026, 11, 30, 23, 30, in: tz))
        time.timeZone = tzone("Asia/Tokyo")
        scheduler.clockDidChange()
        // 23:00 in New York is already 13:00 the next day in Tokyo.
        XCTAssertEqual(scheduler.nextFire, date(2026, 12, 1, 23, 30, in: tzone("Asia/Tokyo")), "re-armed for 23:30 Tokyo time")
        XCTAssertEqual(time.armed?.date, date(2026, 12, 1, 23, 30, in: tzone("Asia/Tokyo")).addingTimeInterval(config.timerSlack))
    }

    func testAnnounceOnlyWhenTheSettingIsOn() async {
        addScene("Good night", device: "lamp", hour: 23, minute: 30)
        var announced: [String] = []
        let quiet = scheduler()
        quiet.onAnnounce = { announced.append($0.sceneName) }
        quiet.start()
        time.now = date(2026, 11, 30, 23, 31, in: tz)
        await fireTimer()
        await quiet.settle()
        XCTAssertEqual(executor.devices.count, 1)
        XCTAssertTrue(announced.isEmpty, "silent by default")
        quiet.stop()

        config.announce = true
        addScene("Morning", device: "fan", hour: 23, minute: 45)
        let loud = scheduler(store: SceneStore(defaults: defaults, announceDelay: 0))
        loud.onAnnounce = { announced.append($0.sceneName) }
        loud.start()
        time.now = date(2026, 11, 30, 23, 46, in: tz)
        await fireTimer()
        await loud.settle()
        XCTAssertEqual(announced, ["Morning"])
    }

    func testScheduledRunIsNotLearnedAsAHabit() async {
        let fan = ControlFixtures.device("fan-study", name: "Study Fan", category: "fs", room: "Study room", spec: ControlFixtures.fanSpec)
        let bridgeStore = DeviceStore(bridge: EchoBridge(), defaults: defaults, reachConfig: TestReach.config)
        bridgeStore.setRosterForTest([fan])
        bridgeStore.applyStatus(fan.id, decoded: ["1": .bool(false), "3": .number(2)])
        let controller = DeviceController(store: bridgeStore, config: ControlConfig(verifyTimeout: 0.2, confirmationDeviceThreshold: 20,
                                                                                   retry: WriteRetryPolicy(maxRetries: 0, backoff: 0.01, minRemaining: 0)))
        let log = CommandLog(fileURL: nil)
        controller.habitRecorder = HabitRecorder(log: log)
        store.add(HomeScene(name: "Fan on", steps: [SceneStep(deviceId: fan.id, action: .power(true))],
                            triggers: [SceneTrigger(hour: 23, minute: 30)]))
        let time = self.time!
        let config = self.config
        let scheduler = SceneScheduler(store: store, executor: controller, defaults: defaults, now: { time.now },
                                       calendar: { time.calendar }, config: { config },
                                       makeTimer: { date, tolerance, fire in time.timer(date, tolerance, fire) })
        scheduler.start()
        time.now = date(2026, 11, 30, 23, 31, in: tz)
        await fireTimer()
        await scheduler.settle()
        XCTAssertEqual(scheduler.lastRun?.result.anySent, true, "the scene really ran")
        XCTAssertEqual(bridgeStore.power(for: fan), true)
        XCTAssertTrue(log.entries.isEmpty, "a scheduled run is not a habit: \(log.entries)")
        XCTAssertFalse(HabitRecorder.isLearnable(.schedule))
        XCTAssertFalse(CommandOrigin.schedule.canConfirm, "a timer can never answer a question")
    }
}

// MARK: - Voice: the housekeeper's scene tools

@MainActor
final class SceneTriggerVoiceTests: XCTestCase {
    private var scenes: SceneStore!
    private var assistant: SceneAssistant!
    private var tools: HousekeeperTools!
    private let fan = ControlFixtures.device("fan-study", name: "Study Fan", category: "fs", room: "Study room", spec: ControlFixtures.fanSpec)
    private let lamp = ControlFixtures.device("lamp-desk", name: "Desk Lamp", category: "dj", room: "Study room", spec: ControlFixtures.lightSpec)

    override func setUp() {
        super.setUp()
        let defaults = UserDefaults(suiteName: "SceneTriggerVoice-\(UUID())")!
        let store = DeviceStore(bridge: EchoBridge(), defaults: defaults, reachConfig: TestReach.config)
        store.setRosterForTest([fan, lamp])
        let controller = DeviceController(store: store, config: ControlConfig(verifyTimeout: 0.2, confirmationDeviceThreshold: 20,
                                                                             retry: WriteRetryPolicy(maxRetries: 0, backoff: 0.01, minRemaining: 0)))
        scenes = SceneStore(defaults: defaults, announceDelay: 0)
        assistant = SceneAssistant(controller: controller)
        assistant.store = scenes
        tools = HousekeeperTools(controller: controller, notes: HouseholdNotes(fileURL: nil))
        tools.sceneAssistant = assistant
        scenes.add(HomeScene(name: "Good night", steps: [SceneStep(deviceId: fan.id, action: .power(false)),
                                                          SceneStep(deviceId: lamp.id, action: .power(false))]))
    }

    private func call(_ name: String, _ arguments: [String: JSONValue]) async -> HousekeeperTools.Outcome {
        await tools.execute(AgentToolCall(id: "1", name: name, arguments: arguments))
    }

    private func trigger(_ time: String, _ days: [String]? = nil) -> JSONValue {
        var object: [String: JSONValue] = ["time": .string(time)]
        if let days { object["days"] = .array(days.map(JSONValue.string)) }
        return .object(object)
    }

    func testUpdateWithATriggerStagesAndOnlySavesAfterYes() async {
        let args: [String: JSONValue] = ["scene": .string("Good night"), "add_triggers": .array([trigger("23:30")])]
        guard case .confirmScene(let question) = await call("update_scene", args) else { return XCTFail("expected a staged change") }
        XCTAssertTrue(question.contains("runs 11:30 PM daily"), question)
        XCTAssertTrue(question.hasSuffix("Save?"), question)
        XCTAssertEqual(assistant.spokenQuestion, "Save the changes to Good night, runs 11:30 PM daily?", "the spoken question names the schedule")
        XCTAssertTrue(scenes.scenes[0].triggers.isEmpty, "staged only: nothing is saved before the household's yes")
        let reply = await assistant.confirm(origin: .voice)
        XCTAssertEqual(reply?.text, "Saved Good night.")
        XCTAssertEqual(scenes.scenes[0].triggers.map(\.summary), ["11:30 PM daily"])
        XCTAssertEqual(scenes.scenes[0].steps.count, 2, "the steps are untouched")
    }

    func testANoDoesNotSaveAndATimerCannotSayYes() async {
        let args: [String: JSONValue] = ["scene": .string("Good night"), "add_triggers": .array([trigger("23:30")])]
        _ = await call("update_scene", args)
        assistant.clearPending()
        let nothing = await assistant.confirm(origin: .voice)
        XCTAssertNil(nothing, "cleared: there is nothing to confirm")
        XCTAssertTrue(scenes.scenes[0].triggers.isEmpty)
        tools.origin = .schedule
        if case .error = await call("update_scene", args) {} else { XCTFail("a scheduled run may not change scenes") }
    }

    func testMakeStartAtNineOnWeekdaysMovesAndStopRemoves() async {
        var scene = scenes.scenes[0]
        scene.triggers = [SceneTrigger(hour: 23, minute: 30)]
        scenes.update(scene)
        let move: [String: JSONValue] = ["scene": .string("good night"), "remove_triggers": .array([trigger("23:30")]),
                                         "add_triggers": .array([trigger("09:00", ["weekdays"])])]
        guard case .confirmScene(let question) = await call("update_scene", move) else { return XCTFail("expected a staged change") }
        XCTAssertTrue(question.contains("runs 9:00 AM weekdays"), question)
        XCTAssertEqual(scenes.scenes[0].triggers.map(\.summary), ["11:30 PM daily"], "unchanged until the yes")
        _ = await assistant.confirm(origin: .text)
        XCTAssertEqual(scenes.scenes[0].triggers.map(\.summary), ["9:00 AM weekdays"])

        let stop: [String: JSONValue] = ["scene": .string("Good night"), "replace_triggers": .array([])]
        guard case .confirmScene(let stopQuestion) = await call("update_scene", stop) else { return XCTFail("expected a staged change") }
        XCTAssertTrue(stopQuestion.contains("no longer runs automatically"), stopQuestion)
        _ = await assistant.confirm(origin: .text)
        XCTAssertTrue(scenes.scenes[0].triggers.isEmpty)
    }

    func testAnEditThatSaysNothingAboutTriggersKeepsThem() async {
        var scene = scenes.scenes[0]
        scene.triggers = [SceneTrigger(hour: 22, minute: 0, weekdays: SceneTrigger.weekendDays)]
        scenes.update(scene)
        let args: [String: JSONValue] = ["scene": .string("Good night"), "add_phrases": .array([.string("bedtime")])]
        _ = await call("update_scene", args)
        _ = await assistant.confirm(origin: .text)
        XCTAssertEqual(scenes.scenes[0].phrases, ["bedtime"])
        XCTAssertEqual(scenes.scenes[0].triggers.map(\.summary), ["Sat, Sun 10:00 PM"], "a voice edit never drops the schedule")
    }

    func testCreateWithATriggerAndListShowsIt() async {
        let handle = tools.handles.handle(for: fan.id) ?? fan.id
        let create: [String: JSONValue] = ["name": .string("Study mode"),
                                           "steps": .array([.object(["handles": .array([.string(handle)]), "action": .string("power_on")])]),
                                           "triggers": .array([trigger("09:10", ["weekdays"])])]
        guard case .confirmScene(let question) = await call("create_scene", create) else { return XCTFail("expected a staged save") }
        XCTAssertTrue(question.contains("runs 9:10 AM weekdays. Save?"), question)
        XCTAssertEqual(scenes.scenes.count, 1)
        _ = await assistant.confirm(origin: .text)
        XCTAssertEqual(scenes.scenes.count, 2)
        guard case .result(let listing) = await call("list_scenes", [:]) else { return XCTFail("list_scenes failed") }
        XCTAssertTrue(listing.contains("Study mode") && listing.contains("runs 9:10 AM weekdays"), listing)
    }

    // MARK: Habit cards

    private func routine(hour: Int = 9, minute: Int = 10, pattern: HabitDayPattern = .weekdays) -> HabitCandidate {
        HabitCandidate(actions: [HabitAction(targetId: fan.id, command: .power(true)), HabitAction(targetId: lamp.id, command: .power(true))],
                       occurrences: 4, typicalTime: HabitTime(hour: hour, minute: minute), dayPattern: pattern, confidence: 1)
    }

    func testHabitCardOffersTheTypicalTimeAndDays() {
        XCTAssertEqual(routine().runAutomaticallyText, "Also run automatically at 9:10 AM on weekdays")
        XCTAssertEqual(routine(hour: 21, minute: 5, pattern: .weekends).suggestedTrigger.summary, "Sat, Sun 9:05 PM")
        XCTAssertEqual(routine(pattern: .daily).suggestedTrigger.weekdays, SceneTrigger.allDays)
    }

    func testSavingAHabitAddsTheTriggerOnlyWhenTicked() {
        XCTAssertNil(assistant.saveSuggestion(routine(), named: "Morning study"))
        XCTAssertTrue(scenes.scenes.last?.triggers.isEmpty == true, "default off: no schedule")
        XCTAssertNil(assistant.saveSuggestion(routine(), named: "Weekday study", runAutomatically: true))
        XCTAssertEqual(scenes.scenes.last?.triggers.map(\.summary), ["9:10 AM weekdays"])
        XCTAssertEqual(scenes.scenes.last?.triggers.first?.enabled, true)
    }

    func testNextRunTextForTheMenu() {
        let tz = tzone("America/New_York")
        let cal = calendar(tz)
        var scene = HomeScene(name: "Good night", triggers: [SceneTrigger(hour: 23, minute: 30)])
        XCTAssertEqual(scene.nextRunText(after: date(2026, 11, 30, 20, 0, in: tz), calendar: cal), "11:30 PM")
        XCTAssertEqual(scene.nextRunText(after: date(2026, 11, 30, 23, 45, in: tz), calendar: cal), "Tue 11:30 PM")
        scene.triggers[0].enabled = false
        XCTAssertNil(scene.nextRunText(after: Date(), calendar: cal))
    }

    func testBadTimeOrDaysAreRejectedBeforeStaging() async {
        for bad in [trigger("25:00"), trigger("noon"), trigger("09:00", ["someday"])] {
            let args: [String: JSONValue] = ["scene": .string("Good night"), "add_triggers": .array([bad])]
            if case .error = await call("update_scene", args) {} else { XCTFail("expected an error for \(bad)") }
        }
        XCTAssertFalse(assistant.hasPending)
    }
}
