import XCTest
@testable import HomeSync

/// An app that only has scenes (the Mac).
@MainActor
private final class ScenesOnly: SyncStores {
    var scenes: [String: Data] = [:]
    func syncState() -> SyncLocalState { SyncLocalState(scenes: scenes) }
    func applySynced(_ merged: SyncDocument) {
        let changes = merged.sceneChanges
        for change in changes.live { scenes[change.id.uuidString] = change.json }
        for id in changes.deleted { scenes[id.uuidString] = nil }
    }
    var syncBackupKeys: [String] { [] }
}

/// Whole rounds through a real file in a temporary folder.
@MainActor
final class HomeSyncEngineTests: XCTestCase {
    private var folder: URL!
    // A quiet time longer than the test: only the rounds awaited here run.
    private let info: [String: Any] = [SyncConfig.fileNameKey: "sync-test.json", SyncConfig.debounceKey: 3600.0,
                                       SyncConfig.requestWaitKey: 60.0, SyncConfig.retryKey: 0.01]
    private var file: URL { folder.appendingPathComponent("sync-test.json") }
    /// What iCloud shows beside the file while a newer one is on its way.
    private var placeholder: URL { folder.appendingPathComponent(".sync-test.json.icloud") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeSyncEngineTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func makeDevice(requestWait: TimeInterval = 60) throws -> (engine: HomeSyncEngine, ledger: SyncLedger, stores: ScenesOnly) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "HomeSyncEngineTests-\(UUID())"))
        // What chooseFolder saves; set directly so each round is awaited here.
        defaults.set(try folder.bookmarkData(), forKey: HomeSyncEngine.bookmarkKey)
        defaults.set(folder.lastPathComponent, forKey: HomeSyncEngine.folderNameKey)
        let ledger = SyncLedger(defaults: defaults)
        let stores = ScenesOnly()
        let config = try XCTUnwrap(SyncConfig(info: info.merging([SyncConfig.requestWaitKey: requestWait]) { $1 }))
        return (HomeSyncEngine(config: config, ledger: ledger, stores: stores, defaults: defaults), ledger, stores)
    }

    /// Another device's change: one new scene in the file.
    private func writeRemoteScene() throws -> [String: Data] {
        let id = UUID().uuidString, scene = Data(#"{"name":"new"}"#.utf8)
        try SyncCodec.encode(SyncDocument(scenes: [id: SyncRecord(value: scene, modifiedAt: Date(), deviceID: "phone")])).write(to: file)
        return [id: scene]
    }

    func testARecordedEditBeatsAnOlderOneAndAnUnrecordedCopy() async throws {
        let id = UUID()
        let old = Data(#"{"name":"four"}"#.utf8), new = Data(#"{"name":"six"}"#.utf8)
        let phone = try makeDevice(), mac = try makeDevice()
        phone.stores.scenes = [id.uuidString: old]
        phone.ledger.noteScene(id: id, json: old)
        mac.stores.scenes = [id.uuidString: new]
        mac.ledger.noteScene(id: id, json: new)
        for device in [phone, mac, phone] { await device.engine.sync() }
        XCTAssertNil(phone.engine.failure)
        XCTAssertEqual(phone.stores.scenes, [id.uuidString: new])
        XCTAssertEqual(mac.stores.scenes, [id.uuidString: new])

        let pad = try makeDevice()
        pad.stores.scenes = [id.uuidString: old]
        await pad.engine.sync()
        XCTAssertEqual(pad.stores.scenes, [id.uuidString: new], "a copy with no recorded edit gives way")
    }

    func testAnUnrecordedSceneNeverBeatsARecordedOneEvenWhenItSyncsFirst() async throws {
        let id = UUID()
        let edited = Data(#"{"name":"edited"}"#.utf8), copy = Data(#"{"name":"copy"}"#.utf8)
        let phone = try makeDevice(), mac = try makeDevice()
        phone.stores.scenes = [id.uuidString: edited]
        phone.ledger.noteScene(id: id, json: edited)
        mac.stores.scenes = [id.uuidString: copy]
        for device in [mac, phone, mac] { await device.engine.sync() }
        XCTAssertEqual(phone.stores.scenes, [id.uuidString: edited])
        XCTAssertEqual(mac.stores.scenes, [id.uuidString: edited])
    }

    func testAnAppWithOnlyScenesPassesTheRestOnUntouched() async throws {
        let stamp = Date(timeIntervalSince1970: 1_765_000_000)
        let on = SyncRecord(value: true, modifiedAt: stamp, deviceID: "phone")
        let room = SyncRecord(value: "Study", modifiedAt: stamp, deviceID: "phone")
        let name = SyncRecord(value: "Desk", modifiedAt: stamp, deviceID: "phone")
        let remote = SyncDocument(favorites: ["tuya:a": on], keepOn: ["tuya:b": on], assignments: ["g": room], aliases: ["l": name])
        try SyncCodec.encode(remote).write(to: file)

        let mac = try makeDevice()
        let id = UUID()
        mac.stores.scenes = [id.uuidString: Data(#"{"name":"new"}"#.utf8)]
        mac.ledger.noteScene(id: id, json: mac.stores.scenes[id.uuidString])
        await mac.engine.sync()
        mac.ledger.noteScene(id: id, json: nil)
        mac.stores.scenes = [:]
        await mac.engine.sync()

        let written = try SyncCodec.decode(Data(contentsOf: file))
        XCTAssertEqual(written.favorites, remote.favorites)
        XCTAssertEqual(written.keepOn, remote.keepOn)
        XCTAssertEqual(written.assignments, remote.assignments)
        XCTAssertEqual(written.aliases, remote.aliases)
        XCTAssertEqual(written.sceneChanges.deleted, [id])
    }

    func testAnUnreadableFileChangesNothing() async throws {
        try Data("not a sync file".utf8).write(to: file)
        let mac = try makeDevice()
        let scenes = [UUID().uuidString: Data("{}".utf8)]
        mac.stores.scenes = scenes
        await mac.engine.sync()
        XCTAssertEqual(mac.engine.failure, .couldntRead)
        XCTAssertEqual(mac.stores.scenes, scenes)
        XCTAssertEqual(try Data(contentsOf: file), Data("not a sync file".utf8))
    }

    /// Starts a sync and returns while its round is reading the file.
    private func startSyncing(_ engine: HomeSyncEngine) async -> Task<Void, Never> {
        let running = Task { await engine.sync() }
        while !engine.isSyncing { await Task.yield() }
        return running
    }

    func testACallDuringARoundReturnsWithWhatTheFileHeldWhenItWasMade() async throws {
        let mac = try makeDevice()
        let running = await startSyncing(mac.engine)
        let scenes = try writeRemoteScene()
        await mac.engine.sync()
        XCTAssertEqual(mac.stores.scenes, scenes)
        XCTAssertFalse(mac.engine.isSyncing)
        await running.value
    }

    func testStoppingDuringARoundTakesNothingMoreFromTheFolder() async throws {
        _ = try writeRemoteScene()
        let mac = try makeDevice()
        let running = await startSyncing(mac.engine)
        mac.engine.stopSyncing()
        await running.value
        XCTAssertEqual(mac.stores.scenes, [:])
        XCTAssertNil(mac.engine.lastSynced)
        XCTAssertFalse(mac.engine.isSyncing)
    }

    func testARequestGetsTheNewerFileStillOnItsWay() async throws {
        try Data().write(to: placeholder)
        let mac = try makeDevice()
        mac.engine.requestArrived()
        while mac.engine.failure != .waitingForICloud { await Task.yield() }
        let scenes = try writeRemoteScene()
        try FileManager.default.removeItem(at: placeholder)
        await mac.engine.latestForRequest()
        XCTAssertEqual(mac.stores.scenes, scenes)
        XCTAssertNil(mac.engine.failure)
    }

    /// The test would take a minute if the limit did not count, and never end if nothing ended the wait.
    func testARequestStopsWaitingForAFileThatNeverComes() async throws {
        try Data().write(to: placeholder)
        let mac = try makeDevice(requestWait: 0.1)
        let started = Date()
        mac.engine.requestArrived()
        await mac.engine.latestForRequest()
        XCTAssertLessThan(Date().timeIntervalSince(started), 30)
        XCTAssertEqual(mac.engine.failure, .waitingForICloud)
        XCTAssertEqual(mac.stores.scenes, [:])
    }

    func testConfigNeedsEveryKey() {
        XCTAssertNotNil(SyncConfig(info: info))
        XCTAssertNil(SyncConfig(info: nil))
        for key in info.keys { XCTAssertNil(SyncConfig(info: info.filter { $0.key != key }), key) }
        XCTAssertNil(SyncConfig(info: info.merging([SyncConfig.fileNameKey: ""]) { $1 }))
        XCTAssertNil(SyncConfig(info: info.merging([SyncConfig.requestWaitKey: -1]) { $1 }))
    }
}
