import XCTest
@testable import HomeSchedules

/// Lights name a timer by its content, so every change gives it a new handle.
@MainActor
final class LightScheduleChangeTests: XCTestCase {
    private final class Lights: ScheduleHost {
        var scheduleOwners = [ScheduleOwner(id: "g", name: "Study", room: nil,
                                            members: [.init(id: "a", name: "Left"), .init(id: "b", name: "Right")])]
        let scheduleReadsAtOnce = 1
        var stored: [String: [ScheduleSlot]] = ["a": [slot(19)], "b": [slot(19)]]
        /// Ends the change of a light this way, after `stored` was touched.
        var ending: [String: ScheduleOutcome] = [:]
        var duringCall: (() -> Void)?
        var silent = false
        var pause = Duration.zero

        func readSchedules(memberID: String) async -> [ScheduleSlot]? {
            duringCall?()
            return silent ? nil : stored[memberID]
        }

        private func change(_ handle: String, _ id: String, _ make: (ScheduleSlot) -> ScheduleSlot?) -> ScheduleOutcome {
            duringCall?()
            if let ending = ending[id] { return ending }
            guard let old = stored[id]?.first(where: { $0.handle == handle }) else { return .outdated }
            let new = make(old).map(named)
            stored[id] = stored[id]?.compactMap { $0 == old ? new : $0 }
            return .confirmed(handle: new?.handle ?? "")
        }

        func setSchedule(_ handle: String, memberID: String, enabled: Bool) async -> ScheduleOutcome {
            try? await Task.sleep(for: pause)
            return change(handle, memberID) { $0.with(enabled: enabled) }
        }
        func removeSchedule(_ handle: String, memberID: String) async -> ScheduleOutcome {
            change(handle, memberID) { _ in nil }
        }
        func editLightSchedule(_ handle: String, memberID: String, _ edit: LightScheduleEdit) async -> ScheduleOutcome {
            change(handle, memberID) { $0.with(edit) }
        }
    }

    private nonisolated static func named(_ slot: ScheduleSlot) -> ScheduleSlot {
        slot.with(handle: "\(slot.time.hour)-\(slot.enabled)")
    }
    private nonisolated static func slot(_ hour: Int) -> ScheduleSlot {
        named(ScheduleSlot(handle: "", time: ScheduleTime(hour: hour, minute: 0, days: [0]),
                           action: ScheduleAction(effect: .on, text: "On"), enabled: true))
    }

    private func make() async -> (Lights, ScheduleCenter) {
        let lights = Lights(), center = ScheduleCenter(host: lights, file: nil)
        await center.refresh()
        return (lights, center)
    }
    private func rows(_ center: ScheduleCenter) -> [ScheduleRow] {
        let board = ScheduleBoard(owners: center.owners)
        return board.active + board.paused
    }

    func testTheRowStaysWholeAndBusyUntilBothLightsAreReadBack() async {
        let (lights, center) = await make()
        var seen: [[Bool]] = []
        lights.duringCall = { [unowned self] in seen.append(rows(center).map(center.isBusy)) }
        await center.setEnabled(rows(center)[0], false)
        XCTAssertEqual(seen, Array(repeating: [true], count: 4))
        XCTAssertEqual(rows(center).map(\.enabled), [false])
        XCTAssertEqual(rows(center).map(center.isBusy), [false])
        XCTAssertFalse(center.isBusy(memberIDs: ["a", "b"]))
        XCTAssertNil(center.notice)
    }

    func testALongChangeSaysSoUntilItEnds() async {
        let lights = Lights(), center = ScheduleCenter(host: lights, file: nil, slowAfter: .zero)
        await center.refresh()
        let row = rows(center)[0]
        XCTAssertFalse(center.isSlow(row))
        lights.pause = .milliseconds(200)
        var seen = false
        lights.duringCall = { seen = seen || center.isSlow(row) }
        await center.setEnabled(row, false)
        XCTAssertTrue(seen)
        XCTAssertEqual(rows(center).map(center.isSlow), [false])
    }

    func testASecondChangeWorksWhenTheReadAfterTheFirstFailed() async {
        let (lights, center) = await make()
        let kept = lights.stored
        lights.silent = true
        await center.setEnabled(rows(center)[0], false)
        XCTAssertNotEqual(lights.stored, kept)
        await center.setEnabled(rows(center)[0], true)
        XCTAssertEqual(lights.stored, kept)
        XCTAssertNil(center.notice)
    }

    func testATimerChangedElsewhereIsReportedNotSilentlyKept() async {
        let (lights, center) = await make()
        let row = rows(center)[0]
        lights.stored["b"] = [Self.slot(20)]
        await center.remove(row)
        XCTAssertEqual(rows(center).map(\.time.hour), [20])
        XCTAssertEqual(center.notice, ScheduleNotice(outdated: ["Right"], lost: []))
    }

    /// A read of the whole home during a change must not take the place of the change's own read.
    func testAWholeHomeReadDuringTheChangeDoesNotHideWhatFailed() async {
        let (lights, center) = await make()
        let row = rows(center)[0]
        lights.stored["b"] = [Self.slot(20)]
        var others: [Task<Void, Never>] = []
        lights.duringCall = { others.append(Task { await center.refresh() }) }
        await center.remove(row)
        lights.duringCall = nil
        for other in others { await other.value }
        XCTAssertEqual(center.notice?.outdated, ["Right"])
    }

    func testLostTimersAreListedAsTheyWere() async throws {
        let (lights, center) = await make()
        lights.ending = ["b": .lost(held: [Self.slot(19)])]
        lights.stored["b"] = []
        await center.setEnabled(rows(center)[0], false)
        let notice = try XCTUnwrap(center.notice)
        XCTAssertTrue(notice.outdated.isEmpty)
        XCTAssertEqual(notice.lost.map(\.name), ["Right"])
        XCTAssertEqual(notice.lost.first?.slots, [Self.slot(19)])
        let words = ScheduleWording(locale: Locale(identifier: "en_GB")), text = words.notice(notice)
        XCTAssertEqual(words.lostList(notice), "Right\n19:00 · On · Mon")
        XCTAssertEqual(words.noticeTitle(notice), "Light schedules need checking")
        XCTAssertTrue(text.hasPrefix("Right: the change failed"), text)
        XCTAssertTrue(text.hasSuffix("19:00 · On · Mon"), text)
    }

    /// The reply got lost but the light did it.
    func testAnUnconfirmedChangeThatLandedIsNotAFailure() async {
        let (lights, center) = await make()
        lights.ending = ["a": .unconfirmed, "b": .unconfirmed]
        lights.stored = lights.stored.mapValues { $0.map { Self.named($0.with(enabled: false)) } }
        await center.setEnabled(rows(center)[0], false)
        XCTAssertEqual(rows(center).map(center.failures), [[]])
        XCTAssertNil(center.notice)
    }
}
