// baseline-guard:allow new test file, no prior baseline
import Foundation
import XCTest
@testable import MyHomeCore

/// Synthetic history on a fixed calendar (UTC, Monday 2026-11-02 is day 0).
private enum Synthetic {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    static let monday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2))!

    static func time(day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        calendar.date(byAdding: DateComponents(day: day, hour: hour, minute: minute, second: second), to: monday)!
    }

    static let fan = "fan-study"
    static let speaker = "speaker-ls"
    static let masterFan = "fan-master"
    static let lamp = "lamp-desk"

    static func entry(_ id: String, _ command: DeviceCommand, _ at: Date, origin: CommandOrigin = .voice) -> LoggedCommand {
        LoggedCommand(deviceId: id, command: command, origin: origin, timestamp: at)
    }

    /// The morning routine: study fan on, speaker on + Aux, master fan off, a minute apart.
    static func morning(day: Int, hour: Int = 9, minute: Int = 0) -> [LoggedCommand] {
        [entry(fan, .power(true), time(day: day, hour, minute)),
         entry(speaker, .power(true), time(day: day, hour, minute + 1)),
         entry(speaker, .input("analog"), time(day: day, hour, minute + 2)),
         entry(masterFan, .power(false), time(day: day, hour, minute + 3))]
    }

    static func miner(minDays: Int = 3) -> HabitMiner {
        HabitMiner(config: HabitConfig(minDays: minDays, calendar: calendar))
    }
}

final class HabitMinerTests: XCTestCase {
    private typealias S = Synthetic

    func testWeekdayMorningRoutineFoundAfterNDaysAndNotBefore() throws {
        let twoDays = (0..<2).flatMap { S.morning(day: $0) }
        XCTAssertTrue(S.miner().mine(twoDays).isEmpty, "two days is not yet a habit")

        let threeDays = (0..<3).flatMap { S.morning(day: $0) }
        let found = S.miner().mine(threeDays)
        let candidate = try XCTUnwrap(found.first)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(candidate.occurrences, 3)
        XCTAssertEqual(candidate.actions.map(\.targetId), [S.fan, S.speaker, S.speaker, S.masterFan])
        XCTAssertEqual(candidate.actions.map(\.command), [.power(true), .power(true), .input("analog"), .power(false)])
        XCTAssertEqual(candidate.typicalTime.hour, 9)
        XCTAssertEqual(candidate.dayPattern, .weekdays)
        XCTAssertEqual(candidate.confidence, 1.0, accuracy: 0.001)
    }

    func testDayPatternWeekendsAndDaily() throws {
        let weekends = [5, 6, 12].flatMap { S.morning(day: $0) }
        XCTAssertEqual(try XCTUnwrap(S.miner().mine(weekends).first).dayPattern, .weekends)
        let mixed = [0, 1, 5, 6].flatMap { S.morning(day: $0) }
        XCTAssertEqual(try XCTUnwrap(S.miner().mine(mixed).first).dayPattern, .daily)
    }

    func testNoisyOneOffsAreIgnoredAndDoNotBreakTheRoutine() throws {
        var history = (0..<5).flatMap { S.morning(day: $0) }
        // A one-off extra command inside the routine's session on day 2.
        history.append(S.entry(S.lamp, .level(30), S.time(day: 2, 9, 4)))
        // Scattered one-offs at other times and days.
        history.append(S.entry(S.lamp, .power(true), S.time(day: 0, 20, 15)))
        history.append(S.entry(S.lamp, .power(true), S.time(day: 3, 14, 5)))
        history.append(S.entry(S.fan, .fanSpeed(3), S.time(day: 4, 22, 40)))
        let found = S.miner().mine(history)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(Set(found[0].actions.map(\.targetId)), [S.fan, S.speaker, S.masterFan])
        XCTAssertEqual(found[0].occurrences, 5)
    }

    func testRoutineMissingOneActionSomeDaysStillYieldsTheFullSet() throws {
        var history = (0..<5).flatMap { S.morning(day: $0) }
        history.removeAll { $0.deviceId == S.masterFan && Synthetic.calendar.component(.day, from: $0.timestamp) == 4 }
        let found = S.miner().mine(history)
        XCTAssertEqual(found.count, 1, "the 4-day full set absorbs the 5-day subset (>= 80%)")
        XCTAssertTrue(found[0].actions.contains { $0.targetId == S.masterFan })
        XCTAssertEqual(found[0].occurrences, 4)
    }

    func testToggleThatCancelsOutIsIgnoredAndLastCommandWins() throws {
        var history: [LoggedCommand] = []
        for day in 0..<3 {
            history += S.morning(day: day)
            history.append(S.entry(S.lamp, .power(true), S.time(day: day, 9, 5)))
            history.append(S.entry(S.lamp, .power(false), S.time(day: day, 9, 6)))
            history.append(S.entry(S.fan, .fanSpeed(1), S.time(day: day, 9, 7)))
            history.append(S.entry(S.fan, .fanSpeed(2), S.time(day: day, 9, 8)))
        }
        let found = try XCTUnwrap(S.miner().mine(history).first)
        XCTAssertFalse(found.actions.contains { $0.targetId == S.lamp }, "on then off in one go changed nothing")
        XCTAssertTrue(found.actions.contains(HabitAction(targetId: S.fan, command: .fanSpeed(2))))
        XCTAssertFalse(found.actions.contains(HabitAction(targetId: S.fan, command: .fanSpeed(1))))
    }

    func testSingleActionIsNeverASuggestion() {
        let history = (0..<6).map { S.entry(S.fan, .power(true), S.time(day: $0, 9, 0)) }
        XCTAssertTrue(S.miner().mine(history).isEmpty)
    }

    func testSceneCoveredSetIsNotSuggested() {
        let history = (0..<4).flatMap { S.morning(day: $0) }
        let sceneSteps: [(String, DeviceCommand)] = [(S.fan, .power(true)), (S.speaker, .power(true)),
                                                     (S.speaker, .input("analog")), (S.masterFan, .power(false)),
                                                     (S.lamp, .power(true))]
        XCTAssertTrue(S.miner().mine(history, existingSceneSets: [sceneSteps]).isEmpty)
        let partial: [(String, DeviceCommand)] = [(S.fan, .power(true)), (S.speaker, .power(true))]
        XCTAssertEqual(S.miner().mine(history, existingSceneSets: [partial]).count, 1, "a scene that covers only part of it does not hide it")
    }

    func testDismissedSetIsNotSuggestedAgain() throws {
        let history = (0..<4).flatMap { S.morning(day: $0) }
        let candidate = try XCTUnwrap(S.miner().mine(history).first)
        XCTAssertTrue(S.miner().mine(history, dismissed: [candidate.fingerprint]).isEmpty)
        let other = [HabitAction(targetId: "x", command: .power(true)).key, HabitAction(targetId: "y", command: .power(true)).key]
        XCTAssertEqual(S.miner().mine(history, dismissed: [other]).count, 1)
    }

    func testFingerprintIsStableText() {
        let action = HabitAction(targetId: "a", command: .input("analog"))
        XCTAssertEqual(action.key, "a\tinput\t\tanalog\t")
    }

    func testDriftingStartTimeStillOneRoutine() throws {
        let starts = [(8, 55), (9, 5), (9, 15), (9, 25)]
        let history = starts.enumerated().flatMap { index, start in
            S.morning(day: index, hour: start.0, minute: start.1)
        }
        XCTAssertEqual(S.miner().mine(history).first?.occurrences, 4)
    }

    func testOlderCommandsOnTheSameDayInDifferentSessionsCountOnce() throws {
        var history = (0..<3).flatMap { S.morning(day: $0) }
        history += S.morning(day: 0, hour: 9, minute: 20)
        XCTAssertEqual(S.miner().mine(history).first?.occurrences, 3, "distinct days, not sessions")
    }
}

@MainActor
final class CommandLogTests: XCTestCase {
    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("habit-log-\(UUID().uuidString).json")
    }

    func testEntryCapKeepsTheNewest() {
        let now = Synthetic.time(day: 10, 12, 0)
        let log = CommandLog(fileURL: nil, maxEntries: 3, maxAge: 1_000_000, clock: { now })
        for index in 0..<5 {
            log.append(Synthetic.entry("d\(index)", .power(true), Synthetic.time(day: 10, 9, index)))
        }
        XCTAssertEqual(log.entries.map(\.deviceId), ["d2", "d3", "d4"])
    }

    func testAgePruningDropsOldEntriesOnAppendAndOnLoad() throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        var now = Synthetic.time(day: 0, 12, 0)
        let day = AppSettings.habitSecondsPerDay
        let log = CommandLog(fileURL: file, maxEntries: 100, maxAge: 3 * day, clock: { now })
        log.append(Synthetic.entry("old", .power(true), now))
        now = Synthetic.time(day: 2, 12, 0)
        log.append(Synthetic.entry("mid", .power(true), now))
        XCTAssertEqual(log.entries.map(\.deviceId), ["old", "mid"])
        now = Synthetic.time(day: 4, 12, 0)
        log.append(Synthetic.entry("new", .power(true), now))
        XCTAssertEqual(log.entries.map(\.deviceId), ["mid", "new"], "older than 3 days is gone")

        now = Synthetic.time(day: 6, 12, 0)
        let reloaded = CommandLog(fileURL: file, maxEntries: 100, maxAge: 3 * day, clock: { now })
        XCTAssertEqual(reloaded.entries.map(\.deviceId), ["new"], "pruned at launch too")
    }

    func testPersistenceRoundTripOfEveryCommand() throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let now = Synthetic.time(day: 1, 12, 0)
        let commands: [DeviceCommand] = [.power(true), .power(false), .level(40), .color(RGB(red: 1, green: 2, blue: 3)),
                                         .colorTemperature(70), .mode("scene"), .fanSpeed(3), .cover(.open), .cover(.stop),
                                         .play("jazz"), .playback(.pause), .volume(25), .mute(true), .mute(false), .input("analog")]
        let log = CommandLog(fileURL: file, clock: { now })
        for (index, command) in commands.enumerated() {
            log.append(Synthetic.entry("dev", command, now.addingTimeInterval(TimeInterval(-index - 1)), origin: .siri))
        }
        let reloaded = CommandLog(fileURL: file, clock: { now })
        XCTAssertEqual(reloaded.entries.compactMap(\.command).sorted { "\($0)" < "\($1)" }, commands.sorted { "\($0)" < "\($1)" })
        XCTAssertEqual(reloaded.entries.count, commands.count)
        XCTAssertEqual(Set(reloaded.entries.map(\.origin)), [.siri])
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
    }

    func testUnknownKindInFileIsSkippedNotFatal() throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let json = """
        [{"deviceId":"a","record":{"kind":"teleport"},"origin":"voice","timestamp":"2026-11-02T09:00:00Z"},
         {"deviceId":"b","record":{"kind":"power","number":1},"origin":"voice","timestamp":"2026-11-02T09:01:00Z"}]
        """
        try json.write(to: file, atomically: true, encoding: .utf8)
        let log = CommandLog(fileURL: file, maxAge: 1_000_000_000, clock: { Synthetic.time(day: 1, 0, 0) })
        XCTAssertEqual(log.entries.map(\.deviceId), ["b"])
        XCTAssertNil(log.problem)
    }

    func testMineFromAReloadedLog() throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let now = Synthetic.time(day: 4, 18, 0)
        let log = CommandLog(fileURL: file, clock: { now })
        for entry in (0..<4).flatMap({ Synthetic.morning(day: $0) }) { log.append(entry) }
        let reloaded = CommandLog(fileURL: file, clock: { now })
        XCTAssertEqual(Synthetic.miner().mine(reloaded.entries).count, 1)
    }
}

@MainActor
final class HabitRecorderTests: XCTestCase {
    private func recorder(enabled: Bool = true) -> (HabitRecorder, CommandLog) {
        let now = Synthetic.time(day: 3, 9, 0)
        let log = CommandLog(fileURL: nil, clock: { now })
        return (HabitRecorder(log: log, isEnabled: { enabled }, clock: { now }), log)
    }

    func testUrlAndDiagnosticOriginsAreNeverRecorded() {
        let (recorder, log) = recorder()
        recorder.record(deviceId: "a", command: .power(true), origin: .url)
        recorder.record(deviceId: "a", command: .power(true), origin: .diagnostic)
        XCTAssertTrue(log.entries.isEmpty)
        for origin in [CommandOrigin.text, .voice, .siri, .model, .dashboard] {
            recorder.record(deviceId: "a", command: .power(true), origin: origin)
        }
        XCTAssertEqual(log.entries.count, 5)
    }

    func testDisabledRecordsNothing() {
        let (recorder, log) = recorder(enabled: false)
        recorder.record(deviceId: "a", command: .power(true), origin: .voice)
        XCTAssertTrue(log.entries.isEmpty)
    }

    func testSuppressedBlockRecordsNothingEvenInChildTasks() async {
        let (recorder, log) = recorder()
        await HabitRecorder.suppressed {
            recorder.record(deviceId: "a", command: .power(true), origin: .voice)
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in recorder.record(deviceId: "b", command: .power(true), origin: .voice) }
            }
        }
        XCTAssertTrue(log.entries.isEmpty)
        recorder.record(deviceId: "c", command: .power(true), origin: .voice)
        XCTAssertEqual(log.entries.map(\.deviceId), ["c"], "recording resumes after the block")
    }

    private func outcome(_ id: String, _ status: OutcomeStatus) -> DeviceOutcome {
        DeviceOutcome(device: DeviceSummary(id: id, name: id, room: "", group: nil, kind: .light, capabilities: [.power],
                                            reachability: .wifi, isControllable: true, isOn: nil, levelPercent: nil),
                      status: status)
    }

    func testOnlySentWritesAreRecordedAndAGroupIsOneEntry() {
        let (recorder, log) = recorder()
        let outcomes = [outcome("ok", .confirmed), outcome("quiet", .unverified("no read-back")),
                        outcome("bad", .rejected("refused")), outcome("off", .denied("offline")),
                        outcome("late", .uncertain("no reply"))]
        recorder.recordSent(command: .power(true), resolution: .none, origin: .voice, outcomes: outcomes)
        XCTAssertEqual(log.entries.map(\.deviceId), ["ok", "quiet"])

        let (groupRecorder, groupLog) = self.recorder()
        let members = [Device(id: "g1", name: "g1", ip: "", version: "3.3", category: "dj", group: "study", online: true, spec: nil, room: ""),
                       Device(id: "g2", name: "g2", ip: "", version: "3.3", category: "dj", group: "study", online: true, spec: nil, room: "")]
        groupRecorder.recordSent(command: .power(true), resolution: .briturnGroup("study", members: members), origin: .voice,
                                 outcomes: [outcome("g1", .confirmed), outcome("g2", .confirmed)])
        XCTAssertEqual(groupLog.entries.map(\.deviceId), [SceneStep.groupTarget("study")])
    }
}

/// Echoes writes back unless the device is listed in `reject`.
private final class HabitBridge: BridgeSending, @unchecked Sendable {
    var reject: Set<String> = []
    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        if let id = payload["id"] as? String, reject.contains(id) { return ["ok": false, "error": "bad device id"] }
        return ["ok": true, "dps": payload["dps"] as Any]
    }
}

/// The real seam: DeviceController.perform with a scripted bridge.
@MainActor
final class HabitControllerSeamTests: XCTestCase {
    private let fan = ControlFixtures.device("fan-study", name: "Study Fan", category: "fs", room: "Study", spec: ControlFixtures.fanSpec)
    private let lamp = ControlFixtures.device("lamp-desk", name: "Desk Lamp", category: "dj", room: "Study", spec: ControlFixtures.lightSpec)
    private var bridge: HabitBridge!
    private var controller: DeviceController!
    private var log: CommandLog!

    override func setUp() {
        super.setUp()
        bridge = HabitBridge()
        let store = DeviceStore(bridge: bridge, defaults: UserDefaults(suiteName: "HabitSeam-\(UUID())")!)
        store.setRosterForTest([fan, lamp])
        store.applyStatus(fan.id, decoded: ["1": .bool(false), "2": .string("custom"), "3": .number(2)])
        store.applyStatus(lamp.id, decoded: ["1": .bool(false), "2": .number(300)])
        controller = DeviceController(store: store, config: ControlConfig(verifyTimeout: 0.2, confirmationDeviceThreshold: 5,
                                                                         retry: WriteRetryPolicy(maxRetries: 0, backoff: 0.01, minRemaining: 0)))
        log = CommandLog(fileURL: nil)
        controller.habitRecorder = HabitRecorder(log: log)
    }

    func testControllerRecordsSentUserCommandsOnly() async {
        _ = await controller.perform(.power(true), on: DeviceQuery(ids: [fan.id]), origin: .voice)
        XCTAssertEqual(log.entries.map(\.deviceId), [fan.id])
        XCTAssertEqual(log.entries.first?.command, .power(true))
        XCTAssertEqual(log.entries.first?.origin, .voice)

        _ = await controller.perform(.power(true), on: DeviceQuery(ids: [lamp.id]), origin: .url)
        _ = await controller.perform(.power(true), on: DeviceQuery(ids: [lamp.id]), origin: .diagnostic)
        XCTAssertEqual(log.entries.count, 1, "url and diagnostic origins are not the household")

        bridge.reject = [lamp.id]
        _ = await controller.perform(.power(true), on: DeviceQuery(ids: [lamp.id]), origin: .voice)
        XCTAssertEqual(log.entries.count, 1, "a refused write is not a habit")
    }

    func testSceneStyleRunInsideSuppressedIsNotRecorded() async {
        let report = await HabitRecorder.suppressed {
            await controller.executeSceneStep(.power(true), deviceId: fan.id, origin: .voice)
        }
        XCTAssertTrue(report.status.wasSent)
        XCTAssertTrue(log.entries.isEmpty)
        _ = await controller.executeSceneStep(.power(true), deviceId: lamp.id, origin: .voice)
        XCTAssertTrue(log.entries.isEmpty, "a scene step suppresses recording itself")
        _ = await controller.perform(.power(false), on: DeviceQuery(ids: [lamp.id]), origin: .voice)
        XCTAssertEqual(log.entries.count, 1, "a plain perform is still a user command")
    }
}

@MainActor
final class HabitAdvisorTests: XCTestCase {
    private func makeAdvisor(log: CommandLog, dismissals: HabitDismissals, scenes: @escaping () -> [[(String, DeviceCommand)]] = { [] },
                             enabled: Bool = true) -> HabitAdvisor {
        HabitAdvisor(log: log, dismissals: dismissals, config: { HabitConfig(calendar: Synthetic.calendar) }, sceneSets: scenes,
                     isEnabled: { enabled }, debounce: 0.05, maxSuggestions: 5, mineAtLaunch: false)
    }

    private func filledLog() -> CommandLog {
        let log = CommandLog(fileURL: nil, clock: { Synthetic.time(day: 5, 0, 0) })
        for entry in (0..<4).flatMap({ Synthetic.morning(day: $0) }) { log.append(entry) }
        return log
    }

    func testSuggestsThenDismissIsRememberedAcrossRelaunch() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("habit-dismissed-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let log = filledLog()
        let advisor = makeAdvisor(log: log, dismissals: HabitDismissals(fileURL: file))
        await advisor.refresh()
        let candidate = try XCTUnwrap(advisor.suggestions.first)
        advisor.dismiss(candidate)
        XCTAssertTrue(advisor.suggestions.isEmpty)

        let relaunched = makeAdvisor(log: log, dismissals: HabitDismissals(fileURL: file))
        await relaunched.refresh()
        XCTAssertTrue(relaunched.suggestions.isEmpty, "dismissed set stays dismissed after relaunch")
    }

    func testAcceptRemovesAndReturnsTheCandidate() async throws {
        let advisor = makeAdvisor(log: filledLog(), dismissals: HabitDismissals(fileURL: nil))
        await advisor.refresh()
        let candidate = try XCTUnwrap(advisor.suggestions.first)
        XCTAssertEqual(advisor.accept(candidate), candidate)
        XCTAssertTrue(advisor.suggestions.isEmpty)
    }

    func testSceneCoverageAndDisabledHideSuggestions() async {
        let covered = (0..<1).map { _ in Synthetic.morning(day: 0).map { ($0.deviceId, $0.command!) } }
        let withScene = makeAdvisor(log: filledLog(), dismissals: HabitDismissals(fileURL: nil), scenes: { covered })
        await withScene.refresh()
        XCTAssertTrue(withScene.suggestions.isEmpty)

        let off = makeAdvisor(log: filledLog(), dismissals: HabitDismissals(fileURL: nil), enabled: false)
        await off.refresh()
        XCTAssertTrue(off.suggestions.isEmpty)
    }

    func testNewLogEntriesTriggerADebouncedRefresh() async throws {
        let log = CommandLog(fileURL: nil, clock: { Synthetic.time(day: 5, 0, 0) })
        let advisor = makeAdvisor(log: log, dismissals: HabitDismissals(fileURL: nil))
        for entry in (0..<4).flatMap({ Synthetic.morning(day: $0) }) { log.append(entry) }
        for _ in 0..<100 where advisor.suggestions.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(advisor.suggestions.count, 1)
    }
}
