import XCTest
@testable import HomeSync

final class SyncMergeTests: XCTestCase {
    private let phone = "device-a"
    private let pad = "device-b"
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func bool(_ value: Bool?, _ seconds: TimeInterval, _ device: String, fresh: Bool = false) -> SyncRecord<Bool> {
        SyncRecord(value: value, modifiedAt: at(seconds), deviceID: device, fresh: fresh)
    }

    private func applied(_ plan: SyncPlan, file: StaticString = #filePath, line: UInt = #line) -> (SyncDocument, Bool)? {
        guard case .apply(let merged, let write) = plan else { XCTFail("expected apply, got skip", file: file, line: line); return nil }
        return (merged, write)
    }

    func testNoRemoteFileIsAnEmptyRemoteAndLocalIsWritten() {
        let local = SyncDocument(favorites: ["tuya:1": bool(true, 5, phone)])
        guard let (merged, write) = applied(SyncMerge.plan(local: local, remote: .missing)) else { return }
        XCTAssertEqual(merged.liveFavorites, ["tuya:1"])
        XCTAssertTrue(write)
    }

    func testNoRemoteFileAndNothingLocalWritesNothing() {
        guard let (merged, write) = applied(SyncMerge.plan(local: .empty, remote: .missing)) else { return }
        XCTAssertEqual(merged, .empty)
        XCTAssertFalse(write)
    }

    func testUnreadableRemoteSkipsTheRound() {
        let local = SyncDocument(favorites: ["tuya:1": bool(true, 5, phone)])
        XCTAssertEqual(SyncMerge.plan(local: local, remote: .unreadable), .skip)
        XCTAssertEqual(SyncMerge.plan(local: local, remote: SyncRemote.from(data: Data("not json".utf8))), .skip)
        XCTAssertEqual(SyncMerge.plan(local: local, remote: SyncRemote.from(data: Data("{\"version\":99}".utf8))), .skip)
        let unreadableConflict = SyncMerge.plan(local: local, remote: .document(.empty), conflicts: [.unreadable])
        XCTAssertEqual(unreadableConflict, .skip)
    }

    func testAddsOnBothSidesAreUnitedAndBothSidesConverge() {
        let local = SyncDocument(favorites: ["a": bool(true, 5, phone)], assignments: ["g1": SyncRecord(value: "Den", modifiedAt: at(5), deviceID: phone)])
        let remote = SyncDocument(favorites: ["b": bool(true, 6, pad)], assignments: ["g2": SyncRecord(value: "Hall", modifiedAt: at(6), deviceID: pad)])
        let one = SyncMerge.merge(local, remote)
        XCTAssertEqual(one.liveFavorites, ["a", "b"])
        XCTAssertEqual(one.liveAssignments, ["g1": "Den", "g2": "Hall"])
        XCTAssertEqual(one, SyncMerge.merge(remote, local), "commutative")
        XCTAssertEqual(SyncMerge.merge(one, one), one, "idempotent")
        XCTAssertEqual(SyncMerge.merge(one, local), one)
    }

    func testNewerDeleteWinsAndStaleCopyDoesNotResurrect() {
        let deleted = SyncDocument(favorites: ["a": bool(false, 10, pad)], assignments: ["g": SyncRecord(value: nil, modifiedAt: at(10), deviceID: pad)])
        let stale = SyncDocument(favorites: ["a": bool(true, 5, phone)], assignments: ["g": SyncRecord(value: "Den", modifiedAt: at(5), deviceID: phone)])
        let merged = SyncMerge.merge(stale, deleted)
        XCTAssertTrue(merged.liveFavorites.isEmpty)
        XCTAssertTrue(merged.liveAssignments.isEmpty)
        // The stale device syncs again later: the tombstone still beats its old copy.
        XCTAssertTrue(SyncMerge.merge(merged, stale).liveFavorites.isEmpty)
        XCTAssertEqual(merged, SyncMerge.merge(deleted, stale))
    }

    func testALateJoiningDevicesOldDataNeverBeatsARealRecord() {
        // The iPad joins later (fresh records stamped at its first merge, time 50) with an old room and a
        // scene the iPhone deleted at time 10: the iPhone's real records win both, whatever the stamps.
        let pad = SyncDocument(
            assignments: ["g": SyncRecord(value: "Dining", modifiedAt: at(50), deviceID: self.pad, fresh: true)],
            scenes: ["s": SyncRecord(value: Data("x".utf8), modifiedAt: at(50), deviceID: self.pad, fresh: true)])
        let file = SyncDocument(
            assignments: ["g": SyncRecord(value: "Study", modifiedAt: at(5), deviceID: phone)],
            scenes: ["s": SyncRecord(value: nil, modifiedAt: at(10), deviceID: phone)])
        for merged in [SyncMerge.merge(pad, file), SyncMerge.merge(file, pad)] {
            XCTAssertEqual(merged.assignments["g"]?.value, "Study")
            XCTAssertNil(merged.scenes["s"]?.value ?? nil)
        }
    }

    func testANewerAddBeatsAnOlderDelete() {
        let deleted = SyncDocument(favorites: ["a": bool(false, 5, pad)])
        let readded = SyncDocument(favorites: ["a": bool(true, 9, phone)])
        XCTAssertEqual(SyncMerge.merge(deleted, readded).liveFavorites, ["a"])
    }

    func testSceneDeleteVsStaleCopy() {
        let json = Data("{\"id\":1}".utf8)
        let stale = SyncDocument(scenes: ["s": SyncRecord(value: json, modifiedAt: at(1), deviceID: phone)])
        let gone = SyncDocument(scenes: ["s": SyncRecord(value: nil, modifiedAt: at(2), deviceID: pad)])
        XCTAssertTrue(SyncMerge.merge(stale, gone).liveScenes.isEmpty)
    }

    func testSameRecordEditedTwiceNewerWinsAndTiesGoToTheLargerDevice() {
        let first = SyncDocument(assignments: ["g": SyncRecord(value: "Den", modifiedAt: at(5), deviceID: phone)])
        let second = SyncDocument(assignments: ["g": SyncRecord(value: "Hall", modifiedAt: at(8), deviceID: pad)])
        XCTAssertEqual(SyncMerge.merge(first, second).liveAssignments, ["g": "Hall"])
        XCTAssertEqual(SyncMerge.merge(second, first).liveAssignments, ["g": "Hall"])
        let tied = SyncDocument(assignments: ["g": SyncRecord(value: "Hall", modifiedAt: at(5), deviceID: pad)])
        XCTAssertEqual(SyncMerge.merge(first, tied).liveAssignments, ["g": "Hall"])
        XCTAssertEqual(SyncMerge.merge(tied, first), SyncMerge.merge(first, tied))
    }

    func testSceneBytesPassThroughUntouched() {
        let odd = Data([0x7b, 0x22, 0x7a, 0x22, 0x3a, 0x31, 0x2c, 0x22, 0x61, 0x22, 0x3a, 0x32, 0x7d])
        let doc = SyncDocument(scenes: ["s": SyncRecord(value: odd, modifiedAt: at(1), deviceID: phone)])
        let merged = SyncMerge.merge(.empty, doc)
        XCTAssertEqual(merged.liveScenes["s"], odd)
    }

    func testKeepOnDisagreementOnATieIsKeptOn() {
        let on = SyncDocument(keepOn: ["a": bool(true, 5, phone)])
        let off = SyncDocument(keepOn: ["a": bool(false, 5, pad)])
        XCTAssertEqual(SyncMerge.merge(on, off).liveKeepOn, ["a"])
        XCTAssertEqual(SyncMerge.merge(off, on), SyncMerge.merge(on, off))
        // Even when the larger device id is the one that switched it off.
        let offLargerDevice = SyncDocument(keepOn: ["a": bool(false, 5, "zzz")])
        XCTAssertEqual(SyncMerge.merge(on, offLargerDevice).liveKeepOn, ["a"])
    }

    func testKeepOnAgainstAFreshMigrationIsKeptOn() {
        let freshOn = SyncDocument(keepOn: ["a": bool(true, 1, phone, fresh: true)])
        let olderOff = SyncDocument(keepOn: ["a": bool(false, 50, pad)])
        let merged = SyncMerge.merge(freshOn, olderOff)
        XCTAssertEqual(merged.liveKeepOn, ["a"])
        XCTAssertEqual(merged.keepOn["a"]?.fresh, false)
        XCTAssertEqual(SyncMerge.merge(olderOff, freshOn), merged)
    }

    func testKeepOnOrdinaryDisagreementIsLastWriterWins() {
        let on = SyncDocument(keepOn: ["a": bool(true, 5, phone)])
        let laterOff = SyncDocument(keepOn: ["a": bool(false, 9, pad)])
        XCTAssertTrue(SyncMerge.merge(on, laterOff).liveKeepOn.isEmpty)
    }

    func testAnExplicitOffAfterTheFailSafeStillWins() {
        let failSafe = SyncMerge.merge(SyncDocument(keepOn: ["a": bool(true, 5, phone)]), SyncDocument(keepOn: ["a": bool(false, 5, pad)]))
        let off = SyncDocument(keepOn: ["a": bool(false, 20, pad)])
        XCTAssertTrue(SyncMerge.merge(failSafe, off).liveKeepOn.isEmpty)
        XCTAssertTrue(SyncMerge.merge(off, failSafe).liveKeepOn.isEmpty)
    }

    func testMigrationOfAnEmptyDeviceAndAFullOneIsTheUnion() {
        let full = SyncLocalState(favorites: ["f1", "f2"], keepOn: ["k1"], assignments: ["g": "Den"], scenes: ["s": Data("{}".utf8)])
        let fullLocal = SyncMigration.localDocument(ledger: .empty, state: full, stamp: at(100), deviceID: phone)
        XCTAssertTrue(fullLocal.favorites.values.allSatisfy { $0.fresh && $0.modifiedAt == at(100) }, "one migration stamp")
        // The phone syncs first: nothing remote.
        guard let (fileAfterPhone, wrote) = applied(SyncMerge.plan(local: fullLocal, remote: .missing)) else { return }
        XCTAssertTrue(wrote)
        // The empty pad migrates: it has nothing, so it emits nothing, in particular no tombstones.
        let emptyLocal = SyncMigration.localDocument(ledger: .empty, state: SyncLocalState(), stamp: at(200), deviceID: pad)
        XCTAssertEqual(emptyLocal, .empty)
        guard let (merged, writePad) = applied(SyncMerge.plan(local: emptyLocal, remote: .document(fileAfterPhone))) else { return }
        XCTAssertFalse(writePad, "nothing new to write")
        XCTAssertEqual(merged.liveFavorites, ["f1", "f2"])
        XCTAssertEqual(merged.liveKeepOn, ["k1"])
        XCTAssertEqual(merged.liveAssignments, ["g": "Den"])
        XCTAssertEqual(merged.liveScenes.count, 1)
        XCTAssertTrue(merged.favorites.values.allSatisfy { !$0.fresh })
    }

    func testMigrationNeverTombstonesWhatIsAbsentLocally() {
        let ledger = SyncDocument(favorites: ["old": bool(true, 3, phone)])
        let local = SyncMigration.localDocument(ledger: ledger, state: SyncLocalState(favorites: ["new"]), stamp: at(9), deviceID: phone)
        XCTAssertEqual(local.favorites["old"]?.value, true)
        XCTAssertEqual(local.favorites["new"]?.value, true)
        XCTAssertEqual(local.favorites.count, 2)
    }

    func testConflictVersionsAreFoldedIn() {
        let main = SyncDocument(favorites: ["a": bool(true, 1, phone)])
        let conflict = SyncDocument(favorites: ["b": bool(true, 2, pad)])
        guard let (merged, write) = applied(SyncMerge.plan(local: .empty, remote: .document(main), conflicts: [.document(conflict)])) else { return }
        XCTAssertEqual(merged.liveFavorites, ["a", "b"])
        XCTAssertTrue(write)
    }

    func testCodecRoundTripKeepsTimestampsExactlyAndIsStable() throws {
        let stamp = Date(timeIntervalSince1970: 1_765_000_000.123456)
        let doc = SyncDocument(favorites: ["a": SyncRecord(value: true, modifiedAt: stamp, deviceID: phone)],
                               scenes: ["s": SyncRecord(value: Data("{\"x\":1}".utf8), modifiedAt: stamp, deviceID: pad)])
        let bytes = try SyncCodec.encode(doc)
        XCTAssertEqual(try SyncCodec.decode(bytes), doc)
        XCTAssertEqual(try SyncCodec.encode(try SyncCodec.decode(bytes)), bytes)
        let newer = SyncDocument.currentVersion + 1
        XCTAssertThrowsError(try SyncCodec.decode(Data("{\"version\":\(newer)}".utf8))) {
            XCTAssertEqual($0 as? SyncCodec.Failure, .unsupportedVersion(newer))
        }
    }

    func testFreshMarkIsNeverWritten() throws {
        let doc = SyncDocument(keepOn: ["a": bool(true, 1, phone, fresh: true)])
        let text = String(decoding: try SyncCodec.encode(doc), as: UTF8.self)
        XCTAssertFalse(text.contains("fresh"))
    }

    // MARK: Light aliases

    private func alias(_ value: String?, _ seconds: TimeInterval, _ device: String, fresh: Bool = false) -> SyncRecord<String> {
        SyncRecord(value: value, modifiedAt: at(seconds), deviceID: device, fresh: fresh)
    }

    func testAliasMergeLaterRenameWinsAndBothSidesConverge() {
        let local = SyncDocument(aliases: ["light-1": alias("Desk", 5, phone), "light-2": alias("Lamp", 5, phone)])
        let remote = SyncDocument(aliases: ["light-1": alias("Reading", 9, pad)])
        let merged = SyncMerge.merge(local, remote)
        XCTAssertEqual(merged.liveAliases, ["light-1": "Reading", "light-2": "Lamp"])
        XCTAssertEqual(merged, SyncMerge.merge(remote, local), "commutative")
        XCTAssertEqual(SyncMerge.merge(merged, merged), merged, "idempotent")
    }

    func testAliasTombstoneBeatsAnEarlierNameAndLosesToALaterOne() {
        let named = SyncDocument(aliases: ["light-1": alias("Desk", 5, phone)])
        let cleared = SyncDocument(aliases: ["light-1": alias(nil, 8, pad)])
        XCTAssertEqual(SyncMerge.merge(named, cleared).liveAliases, [:])
        XCTAssertNotNil(SyncMerge.merge(named, cleared).aliases["light-1"], "the tombstone is kept")
        let renamedAgain = SyncDocument(aliases: ["light-1": alias("Back", 12, phone)])
        XCTAssertEqual(SyncMerge.merge(cleared, renamedAgain).liveAliases, ["light-1": "Back"])
    }

    func testFreshAliasLosesToARealRenameAndToATombstone() {
        let migrated = SyncDocument(aliases: ["light-1": alias("Old", 100, phone, fresh: true)])
        let real = SyncDocument(aliases: ["light-1": alias("Real", 5, pad)])
        XCTAssertEqual(SyncMerge.merge(migrated, real).liveAliases, ["light-1": "Real"])
        let cleared = SyncDocument(aliases: ["light-1": alias(nil, 5, pad)])
        XCTAssertEqual(SyncMerge.merge(migrated, cleared).liveAliases, [:])
    }

    func testMigrationStampsExistingAliasesFreshAndKeepsALedgerTombstone() {
        let ledger = SyncDocument(aliases: ["light-2": alias(nil, 3, phone)])
        let state = SyncLocalState(aliases: ["light-1": "Desk"])
        let local = SyncMigration.localDocument(ledger: ledger, state: state, stamp: at(50), deviceID: phone)
        XCTAssertEqual(local.aliases["light-1"], alias("Desk", 50, phone, fresh: true))
        XCTAssertEqual(local.aliases["light-2"], alias(nil, 3, phone))
        // A name already recorded for the same value is left as the user stamped it.
        let recorded = SyncDocument(aliases: ["light-1": alias("Desk", 4, phone)])
        XCTAssertEqual(SyncMigration.localDocument(ledger: recorded, state: state, stamp: at(50), deviceID: phone).aliases["light-1"],
                       alias("Desk", 4, phone))
    }

    func testAliasesRoundTripAndAnOldFileWithoutThemDecodes() throws {
        let doc = SyncDocument(aliases: ["light-1": alias("Desk", 5, phone), "light-2": alias(nil, 6, pad)])
        XCTAssertEqual(try SyncCodec.decode(try SyncCodec.encode(doc)), doc)
        let old = Data("{\"version\":1,\"favorites\":{},\"keepOn\":{},\"assignments\":{},\"scenes\":{}}".utf8)
        XCTAssertEqual(try SyncCodec.decode(old), emptyVersion1)
        // Read as it is, then written again in the current version, so an older app stops rather than drops steps it cannot read.
        let (merged, write) = try XCTUnwrap(applied(SyncMerge.plan(local: .empty, remote: SyncRemote.from(data: old))))
        XCTAssertEqual(merged, .empty)
        XCTAssertTrue(write)
    }

    private var emptyVersion1: SyncDocument {
        var document = SyncDocument.empty
        document.version = 1
        return document
    }

    func testAFileWithAnUnknownFutureKeyStillDecodes() throws {
        let future = Data("{\"version\":1,\"favorites\":{},\"keepOn\":{},\"assignments\":{},\"scenes\":{},\"aliases\":{},\"somethingNew\":{\"x\":1}}".utf8)
        XCTAssertEqual(try SyncCodec.decode(future), emptyVersion1)
    }
}
