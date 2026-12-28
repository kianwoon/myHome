import XCTest
@testable import HomeSchedules

@MainActor
final class ScheduleCenterTests: XCTestCase {
    private final class Home: ScheduleHost {
        var scheduleOwners: [ScheduleOwner]
        var scheduleReadsAtOnce = 2
        var stored: [String: [ScheduleSlot]] = [:]
        var silent: Set<String> = []
        var refusing: Set<String> = []
        private(set) var reads: [String] = []
        private(set) var writes: [String] = []
        /// Runs once, after a device answered and before the app hears it.
        var duringRead: (() async -> Void)?
        /// Changes land but are not confirmed.
        var losesReplies = false
        private var running = 0
        private(set) var mostAtOnce = 0

        init(_ members: [String]) {
            scheduleOwners = [ScheduleOwner(id: "g", name: "g", room: nil, members: members.map { .init(id: $0, name: $0) })]
        }

        func readSchedules(memberID: String) async -> [ScheduleSlot]? {
            reads.append(memberID)
            running += 1
            mostAtOnce = max(mostAtOnce, running)
            await Task.yield()
            running -= 1
            let answer = silent.contains(memberID) ? nil : stored[memberID] ?? []
            await duringRead?()
            return answer
        }

        func setSchedule(_ handle: String, memberID: String, enabled: Bool) async -> ScheduleOutcome {
            writes.append(memberID)
            if refusing.contains(memberID) { return .unconfirmed }
            stored[memberID] = stored[memberID]?.map { $0.handle == handle ? slot(handle, enabled: enabled) : $0 }
            return ScheduleOutcome(done: !losesReplies)
        }

        func editLightSchedule(_ handle: String, memberID: String, _ edit: LightScheduleEdit) async -> ScheduleOutcome {
            writes.append(memberID)
            if refusing.contains(memberID) { return .unconfirmed }
            stored[memberID] = stored[memberID]?.map { $0.handle == handle ? $0.with(edit) : $0 }
            return .confirmed(handle: nil)
        }

        func removeSchedule(_ handle: String, memberID: String) async -> ScheduleOutcome {
            stored[memberID]?.removeAll { $0.handle == handle }
            return .confirmed(handle: nil)
        }
    }

    private nonisolated static func slot(_ handle: String, enabled: Bool = true, editable: Bool = true) -> ScheduleSlot {
        ScheduleSlot(handle: handle, time: ScheduleTime(hour: 19, minute: 0, days: Set(0...6)),
                     action: ScheduleAction(effect: .on, text: "On"), enabled: enabled, editable: editable)
    }

    private func board(_ center: ScheduleCenter) -> ScheduleBoard { ScheduleBoard(owners: center.owners) }

    func testReadsEveryDeviceOnceWithinTheLimit() async {
        let home = Home(["a", "b", "c", "d", "e"])
        let center = ScheduleCenter(host: home, file: nil)
        await center.refresh()
        XCTAssertEqual(home.reads.sorted(), ["a", "b", "c", "d", "e"])
        XCTAssertLessThanOrEqual(home.mostAtOnce, 2)
        XCTAssertNil(center.progress)
        XCTAssertNotNil(center.completedAt)
    }

    func testACallDuringAReadJoinsIt() async {
        let home = Home(["a", "b"])
        let center = ScheduleCenter(host: home, file: nil)
        async let first: Void = center.refresh()
        async let second: Void = center.refresh()
        _ = await (first, second)
        XCTAssertEqual(home.reads.count, 2)
    }

    func testASilentDeviceKeepsItsEarlierSchedulesAndIsNamed() async {
        let home = Home(["a"])
        home.stored["a"] = [Self.slot("1")]
        let center = ScheduleCenter(host: home, file: nil)
        await center.refresh()
        home.silent = ["a"]
        await center.refresh()
        XCTAssertEqual(board(center).active.count, 1)
        XCTAssertEqual(board(center).unread.map(\.id), ["a"])
    }

    func testTheLastReadSurvivesARelaunch() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let home = Home(["a"])
        home.stored["a"] = [Self.slot("1")]
        await ScheduleCenter(host: home, file: file).refresh()
        XCTAssertEqual(board(ScheduleCenter(host: home, file: file)).active.count, 1)
    }

    func testAPartlyFailedChangeNamesTheDeviceAndShowsWhatIsReallyStored() async {
        let home = Home(["a", "b"])
        home.stored = ["a": [Self.slot("1")], "b": [Self.slot("1")]]
        home.refusing = ["b"]
        let center = ScheduleCenter(host: home, file: nil)
        await center.refresh()
        let row = board(center).active[0]
        await center.setEnabled(row, false)
        XCTAssertEqual(board(center).active.map(center.failures), [["b"]])
        XCTAssertEqual(board(center).paused.map(center.failures), [[]])
        XCTAssertEqual(board(center).paused.flatMap(\.targets).map(\.memberID), ["a"])
        XCTAssertEqual(board(center).active.flatMap(\.targets).map(\.memberID), ["b"])
    }

    func testAnEditReachesEveryLightAndNamesTheOneThatRefused() async {
        let home = Home(["a", "b"])
        home.stored = ["a": [Self.slot("1")], "b": [Self.slot("1")]]
        home.refusing = ["b"]
        let center = ScheduleCenter(host: home, file: nil)
        await center.refresh()
        let time = ScheduleTime(hour: 20, minute: 15, days: [0])
        await center.editLight(board(center).active[0], LightScheduleEdit(time: time, action: nil))
        XCTAssertEqual(board(center).active.map(\.time.hour), [19, 20])
        XCTAssertEqual(board(center).active.map(center.failures), [["b"], []])
        XCTAssertEqual(board(center).active.map(\.action.text), ["On", "On"])
    }

    func testAShowOnlyRowIsNeverWritten() async {
        let home = Home(["a"])
        home.stored["a"] = [Self.slot("1", editable: false)]
        let center = ScheduleCenter(host: home, file: nil)
        await center.refresh()
        await center.setEnabled(board(center).active[0], false)
        XCTAssertTrue(home.writes.isEmpty)
    }

    func testAConfirmedChangeStandsWhenTheNextReadFails() async {
        let home = Home(["a"])
        home.stored["a"] = [Self.slot("1")]
        let center = ScheduleCenter(host: home, file: nil)
        await center.refresh()
        home.silent = ["a"]
        await center.setEnabled(board(center).active[0], false)
        XCTAssertEqual(board(center).paused.map(center.failures), [[]])
        await center.remove(board(center).paused[0])
        XCTAssertTrue(board(center).paused.isEmpty)
        XCTAssertEqual(board(center).unread.count, 1)
    }

    func testAnUnconfirmedChangeThatLandedIsNotAFailure() async {
        let home = Home(["a"])
        home.stored["a"] = [Self.slot("1")]
        home.losesReplies = true
        let center = ScheduleCenter(host: home, file: nil)
        await center.refresh()
        await center.setEnabled(board(center).active[0], false)
        XCTAssertEqual(board(center).paused.map(center.failures), [[]])
    }

    func testAFailureIsForgottenWhenTheDeviceAnswersAgain() async {
        let home = Home(["a"])
        home.stored["a"] = [Self.slot("1")]
        home.refusing = ["a"]
        let center = ScheduleCenter(host: home, file: nil)
        await center.refresh()
        await center.setEnabled(board(center).active[0], false)
        XCTAssertEqual(board(center).active.map(center.failures), [["a"]])
        await center.refresh()
        XCTAssertEqual(board(center).active.map(center.failures), [[]])
    }

    func testAnEarlierReadThatEndsLaterIsDropped() async {
        let home = Home(["a"])
        home.stored["a"] = [Self.slot("1")]
        let center = ScheduleCenter(host: home, file: nil)
        await center.refresh()
        let row = board(center).active[0]
        home.duringRead = { [unowned home] in
            home.duringRead = nil
            await center.setEnabled(row, false)
        }
        await center.refresh()
        XCTAssertTrue(board(center).active.isEmpty)
        XCTAssertEqual(board(center).paused.count, 1)
    }

    func testADeviceThatArrivesDuringTheReadIsReadToo() async {
        let home = Home(["a"])
        let center = ScheduleCenter(host: home, file: nil)
        home.duringRead = { [unowned home] in
            home.duringRead = nil
            home.scheduleOwners.append(ScheduleOwner(id: "late", name: "late", room: nil, members: [.init(id: "z", name: "z")]))
        }
        await center.refresh()
        XCTAssertEqual(home.reads, ["a", "z"])
    }

    func testNoAnswerAtAllIsNeitherAReadNorAnEmptyHome() async {
        let home = Home(["a"])
        home.silent = ["a"]
        let center = ScheduleCenter(host: home, file: nil)
        await center.refresh()
        XCTAssertNil(center.completedAt)
        XCTAssertFalse(board(center).isEmpty)
        XCTAssertEqual(board(center).unread.map(\.id), ["a"])
    }

    func testRemoveTakesTheRowAway() async {
        let home = Home(["a"])
        home.stored["a"] = [Self.slot("1")]
        let center = ScheduleCenter(host: home, file: nil)
        await center.refresh()
        await center.remove(board(center).active[0])
        XCTAssertTrue(board(center).active.isEmpty)
    }
}
