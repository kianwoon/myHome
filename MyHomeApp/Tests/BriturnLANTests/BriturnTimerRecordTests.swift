import XCTest
@testable import BriturnLAN

/// One-slot timer changes against a fake bulb that stores what it is sent.
final class BriturnTimerRecordTests: XCTestCase {
    private let host = "127.0.0.1"
    private let id = "briturn-aabbcc001122"
    private let on = "01f0130000fe0ee001002300000000000000000000"
    private let pausedOff = "020f070a00fe0ee001002400000000000000000000"
    private let scene = "03f0150000fe03e00199"

    private var state: [UInt8] { bytes(hex: Vectors.section("frames")["fw10_colour"] as! String) }
    private var table: [UInt8] {
        bytes(hex: "e006" + on + pausedOff + scene + "04000000000000" + "05000000000000" + "06000000000000")
    }

    /// The table once every slot frame in `write` is stored.
    private func applied(_ table: [UInt8], _ write: [UInt8]) -> [UInt8] {
        var records = BriturnTimerRecord.table(table)!
        var rest = write[...]
        while let record = BriturnTimerRecord.first(in: rest.dropFirst(2)) {
            records[Int(record.index) - 1] = record
            rest = rest.dropFirst(record.frame.count)
        }
        return [0xE0, 0x06] + records.flatMap(\.body)
    }

    private func client(_ bulb: FakeBulb, _ responder: FakeDiscoveryResponder) -> BriturnLANClient {
        BriturnLANClient(config: testConfig(tcpPort: bulb.port, discoveryPort: responder.port))
    }

    private func responder(_ mac: String = "AABBCC001122") -> FakeDiscoveryResponder {
        FakeDiscoveryResponder(replies: ["127.0.0.1,\(mac),AK001-ZJ2002"])
    }

    private func message(_ work: () async throws -> Void) async -> String? {
        do {
            try await work()
            return nil
        } catch {
            return (error as? BriturnLANError)?.message ?? error.localizedDescription
        }
    }

    // MARK: Records

    func testEveryRecordGoesBackAsTheBytesItCameFrom() {
        let records = BriturnTimerRecord.table(table)!
        XCTAssertEqual([0xE0, 0x06] + records.flatMap(\.body), table)
        XCTAssertTrue(records.allSatisfy { $0.frame == [0xE0, 0x05] + $0.body })
    }

    func testAHandleIsOneWholeRecordOrNothing() {
        for record in BriturnTimerRecord.table(table)! {
            XCTAssertEqual(BriturnTimerRecord(handle: record.handle), record)
        }
        for bad in ["", "1", "0", "zz", String(on.dropLast(2)), on + "00"] {
            XCTAssertNil(BriturnTimerRecord(handle: bad), bad)
        }
    }

    func testAnEditKeepsWhatItDoesNotNameAndARemovalEmptiesTheSlot() throws {
        let records = BriturnTimerRecord.table(table)!
        let sceneEdit = BriturnTimerChange.edited(hour: 6, minute: 5, weekdays: [0, 6], on: nil)
        XCTAssertEqual(try sceneEdit.applied(to: records[2]).handle, "03f00605008203e00199")
        let pausedEdit = BriturnTimerChange.edited(hour: 8, minute: 30, weekdays: Set(0...6), on: true)
        XCTAssertEqual(try pausedEdit.applied(to: records[1]).handle, "020f081e00fe0ee001002300000000000000000000",
                       "a paused timer stays paused")
        XCTAssertEqual(try BriturnTimerChange.removed.applied(to: records[0]).handle, "01000000000000")
        let noDay = BriturnTimerChange.edited(hour: 8, minute: 0, weekdays: [], on: nil)
        XCTAssertThrowsError(try noDay.applied(to: records[0]))
        let noSuchHour = BriturnTimerChange.edited(hour: 24, minute: 0, weekdays: [1], on: nil)
        XCTAssertThrowsError(try noSuchHour.applied(to: records[0]))
    }

    // MARK: Changes

    func testPauseAndResumeSendOnlyTheOneSlot() async throws {
        let bulb = FakeBulb(), found = responder()
        bulb.serve(state: state, e0: table)
        bulb.store(applied)
        let client = client(bulb, found)
        let before = try await client.timerRecords(ip: host)
        let paused = before[0].switched(on: false)
        try await client.changeTimer(id: id, ip: host, handle: before[0].handle, .enabled(false))
        let middle = try await client.timerRecords(ip: host)
        XCTAssertEqual(middle, [paused] + before.dropFirst())
        try await client.changeTimer(id: id, ip: host, handle: paused.handle, .enabled(true))
        let after = try await client.timerRecords(ip: host)
        XCTAssertEqual(after, before)
        XCTAssertEqual(bulb.writes(count: 2).map(hex),
                       ["e005010f130000fe0ee001002300000000000000000000", "e005" + on])
    }

    func testTwoChangesAtOnceBothStand() async throws {
        let bulb = FakeBulb(), found = responder()
        bulb.serve(state: state, e0: table)
        bulb.store(applied)
        let client = client(bulb, found)
        let before = try await client.timerRecords(ip: host)
        let changed = [before[0].switched(on: false), before[1].switched(on: true)]
        async let first = client.changeTimer(id: id, ip: host, handle: before[0].handle, .enabled(false))
        async let second = client.changeTimer(id: id, ip: host, handle: before[1].handle, .enabled(true))
        let handles = try await [first, second]
        XCTAssertEqual(handles, changed.map(\.handle))
        let after = try await client.timerRecords(ip: host)
        XCTAssertEqual(after, changed + before.dropFirst(2))
    }

    func testAnotherSlotTheLightDamagedIsPutBack() async throws {
        let bulb = FakeBulb(), found = responder()
        bulb.serve(state: state, e0: table)
        var damaged = false
        bulb.store { [self] table, write in
            let next = applied(table, write)
            if damaged { return next }
            damaged = true
            return applied(next, bytes(hex: "e00502000000000000"))
        }
        let client = client(bulb, found)
        let before = try await client.timerRecords(ip: host)
        let failure = await message {
            try await client.changeTimer(id: id, ip: host, handle: before[0].handle, .enabled(false))
        }
        XCTAssertEqual(failure, "the light did not store the timer as sent")
        let after = try await client.timerRecords(ip: host)
        XCTAssertEqual(after, before)
    }

    /// A read asked for halfway through a change that is then put back shows the earlier table, not the change.
    func testAReadWaitsForTheChangeBeforeIt() async throws {
        let bulb = FakeBulb(), found = responder()
        bulb.serve(state: state, e0: table)
        var damaged = false
        let wrote = expectation(description: "written")
        bulb.store { [self] table, write in
            let next = applied(table, write)
            if damaged { return next }
            damaged = true
            wrote.fulfill()
            return applied(next, bytes(hex: "e00502000000000000"))
        }
        let client = client(bulb, found)
        let before = try await client.timerRecords(ip: host)
        async let change = message {
            try await client.changeTimer(id: id, ip: host, handle: before[0].handle, .enabled(false))
        }
        await fulfillment(of: [wrote], timeout: 10)
        let read = try await client.timers(ip: host)
        XCTAssertEqual(read.handles, before.map(\.handle))
        _ = await change
    }

    func testRestoreSendsAllSixSavedSlotsInOrder() async throws {
        let bulb = FakeBulb(), found = responder()
        bulb.serve(state: state, e0: bytes(hex: "e006" + (1...6).map { "0\($0)000000000000" }.joined()))
        bulb.store(applied)
        let client = client(bulb, found)
        let saved = BriturnTimerRecord.table(table)!
        try await client.restoreTimers(id: id, ip: host, saved)
        let held = try await client.timerRecords(ip: host)
        XCTAssertEqual(held, saved)
        XCTAssertEqual(bulb.writes(count: 1), [saved.flatMap(\.frame)])
        let short = await message { try await client.restoreTimers(id: id, ip: host, Array(saved.prefix(2))) }
        XCTAssertEqual(short, "a saved table has six timers")
    }

    /// The light takes the write and never answers a table read again.
    func testALostLightIsReportedWithItsSavedTimers() async throws {
        let bulb = FakeBulb(), found = responder()
        bulb.serve(state: state, e0: table)
        bulb.store { _, _ in [] }
        let client = client(bulb, found)
        let before = try await client.timerRecords(ip: host)
        do {
            try await client.changeTimer(id: id, ip: host, handle: before[0].handle, .enabled(false))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? BriturnTimersNotRestored)?.saved, before)
            XCTAssertEqual(BriturnTimerFailure(error), .lost)
        }
    }

    func testNothingIsSentToAnotherLightOrOverAChangedTimer() async throws {
        let bulb = FakeBulb(), other = responder("AABBCC009999"), found = responder()
        bulb.serve(state: state, e0: table)
        let slot = BriturnTimerRecord.table(table)![0]
        let stranger = client(bulb, other)
        let wrongLight = await message {
            try await stranger.changeTimer(id: id, ip: host, handle: slot.handle, .enabled(false))
        }
        XCTAssertEqual(wrongLight, "the light did not answer at its address")
        let client = client(bulb, found)
        let changed = await message {
            try await client.changeTimer(id: id, ip: host, handle: slot.switched(on: false).handle, .enabled(true))
        }
        XCTAssertEqual(changed, "this timer has changed on the light; reload and try again")
        XCTAssertTrue(bulb.writes(count: 0).isEmpty)
    }
}
