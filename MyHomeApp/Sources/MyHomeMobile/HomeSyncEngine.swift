import Combine
import Foundation
import HomeSync
import os

/// Where the sync file's name and the quiet time before a sync come from: two keys of `MobileInfo.plist`
/// (merged into the app's Info.plist). Nothing is assumed when a key is missing: sync is then unavailable.
struct SyncConfig: Equatable {
    static let fileNameKey = "MyHomeSyncFileName"
    static let debounceKey = "MyHomeSyncDebounceSeconds"

    let fileName: String
    let debounceSeconds: TimeInterval

    init?(info: [String: Any]?) {
        guard let name = info?[Self.fileNameKey] as? String, !name.isEmpty,
              let debounce = (info?[Self.debounceKey] as? NSNumber)?.doubleValue, debounce >= 0 else { return nil }
        fileName = name
        debounceSeconds = debounce
    }
}

/// Keeps favorites, Keep on, room assignments, scenes and light names in step with the other device through one JSON
/// file in a folder the user picked in iCloud Drive (a security-scoped bookmark; no iCloud entitlement).
/// Each round: coordinated read -> `SyncMerge.plan` -> apply to the local stores -> coordinated write (only
/// if the merge changed the file). Any trouble reading skips the round and leaves this device untouched.
@MainActor
final class HomeSyncEngine: ObservableObject {
    /// Why the last round did not complete, in the words the screen shows.
    enum Failure: Equatable {
        case folderUnavailable, couldntRead, couldntWrite, waitingForICloud
    }

    static let bookmarkKey = "myhome.sync.folderBookmark"
    static let folderNameKey = "myhome.sync.folderName"
    static let lastSyncedKey = "myhome.sync.lastSynced"
    static let backupKey = "myhome.sync.backup"

    @Published private(set) var folderName: String?
    @Published private(set) var lastSynced: Date?
    @Published private(set) var failure: Failure?
    @Published private(set) var isSyncing = false

    private let config: SyncConfig
    private let defaults: UserDefaults
    private let ledger: SyncLedger
    private let favorites: FavoritesStore
    private let keepOn: KeepOnStore
    private let assignments: RoomAssignments
    private let scenes: SceneStore
    private let briturn: BriturnModel
    private var debounceTask: Task<Void, Never>?
    private var rerunRequested = false
    private var observer: NSObjectProtocol?
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "sync")

    var isChosen: Bool { defaults.data(forKey: Self.bookmarkKey) != nil }

    init(config: SyncConfig, ledger: SyncLedger, favorites: FavoritesStore, keepOn: KeepOnStore,
         assignments: RoomAssignments, scenes: SceneStore, briturn: BriturnModel, defaults: UserDefaults = .standard) {
        self.config = config
        self.defaults = defaults
        self.ledger = ledger
        self.favorites = favorites
        self.keepOn = keepOn
        self.assignments = assignments
        self.scenes = scenes
        self.briturn = briturn
        folderName = defaults.string(forKey: Self.folderNameKey)
        lastSynced = defaults.object(forKey: Self.lastSyncedKey) as? Date
        observer = NotificationCenter.default.addObserver(forName: .syncLocalChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scheduleSync() }
        }
    }

    deinit {
        if let observer = observer { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: Folder choice

    /// The folder the user picked in the document picker: remember it as a bookmark, then sync.
    func chooseFolder(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else {
            if case .failure = result { failure = .folderUnavailable }
            return
        }
        guard url.startAccessingSecurityScopedResource() else { failure = .folderUnavailable; return }
        defer { url.stopAccessingSecurityScopedResource() }
        // .minimalBookmark as in Apple's "Providing access to directories"; iOS has no .withSecurityScope.
        guard let bookmark = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) else {
            failure = .folderUnavailable
            return
        }
        defaults.set(bookmark, forKey: Self.bookmarkKey)
        defaults.set(url.lastPathComponent, forKey: Self.folderNameKey)
        folderName = url.lastPathComponent
        failure = nil
        Task { await sync() }
    }

    /// Forgets the folder. The local stores and the recorded changes stay as they are.
    func stopSyncing() {
        debounceTask?.cancel()
        for key in [Self.bookmarkKey, Self.folderNameKey, Self.lastSyncedKey] { defaults.removeObject(forKey: key) }
        folderName = nil
        lastSynced = nil
        failure = nil
    }

    /// The saved folder, opened for access; a stale bookmark is saved again. Nil when it cannot be used.
    private func openFolder() -> URL? {
        guard let data = defaults.data(forKey: Self.bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else { return nil }
        if stale, let fresh = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(fresh, forKey: Self.bookmarkKey)
        }
        return url
    }

    // MARK: Triggers

    /// A sync after the user's changes go quiet; nothing when no folder is chosen.
    private func scheduleSync() {
        guard isChosen else { return }
        debounceTask?.cancel()
        let delay = config.debounceSeconds
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    // MARK: One round

    /// Single flight: a call while a round runs asks for one more round afterwards.
    func sync() async {
        guard isChosen else { return }
        if isSyncing { rerunRequested = true; return }
        isSyncing = true
        defer { isSyncing = false }
        var retriedWrite = false
        repeat {
            rerunRequested = false
            // The file changed between our read and write (the other device synced at the same time): read again, once.
            if await runRound() == .writeFailed, !retriedWrite {
                retriedWrite = true
                rerunRequested = true
            }
        } while rerunRequested && isChosen
    }

    private enum RoundResult { case done, writeFailed }

    @discardableResult
    private func runRound() async -> RoundResult {
        guard let folder = openFolder() else { failure = .folderUnavailable; return .done }
        defer { folder.stopAccessingSecurityScopedResource() }
        backupBeforeFirstSync()
        let access = SyncFileAccess(folder: folder, fileName: config.fileName)
        let outcome = await Task.detached { access.read() }.value
        guard case .read(let remote, let conflicts, let conflictVersions, let modified) = outcome else {
            if case .notDownloaded = outcome { failure = .waitingForICloud } else { failure = .couldntRead }
            return .done
        }
        // The local side is built now, after the read, so edits made while it ran are included.
        let local = SyncMigration.localDocument(ledger: ledger.document, state: localState(), stamp: Date(), deviceID: ledger.deviceID)
        guard case .apply(let merged, let writeNeeded) = SyncMerge.plan(local: local, remote: remote, conflicts: conflicts) else {
            failure = .couldntRead
            return .done
        }
        apply(merged)
        if writeNeeded {
            guard let data = try? SyncCodec.encode(merged) else { failure = .couldntWrite; return .done }
            let wrote = await Task.detached { access.write(data, expectedModified: modified, resolving: conflictVersions) }.value
            guard wrote else { failure = .couldntWrite; return .writeFailed }
        } else {
            access.resolve(conflictVersions)
        }
        failure = nil
        let now = Date()
        lastSynced = now
        defaults.set(now, forKey: Self.lastSyncedKey)
        return .done
    }

    // MARK: Local stores

    private func localState() -> SyncLocalState {
        var sceneJSON: [String: Data] = [:]
        for scene in scenes.scenes { sceneJSON[scene.id.uuidString] = SceneStore.syncJSON(scene) }
        return SyncLocalState(favorites: favorites.keys, keepOn: keepOn.keys, assignments: assignments.byGroup,
                              scenes: sceneJSON, aliases: briturn.aliases)
    }

    /// Puts the merged result in the stores and the ledger, without counting it as a local edit.
    private func apply(_ merged: SyncDocument) {
        favorites.applySynced(merged.liveFavorites)
        keepOn.applySynced(merged.liveKeepOn)
        assignments.applySynced(merged.liveAssignments)
        briturn.applySyncedAliases(merged.liveAliases)
        var upserts: [(at: Date, scene: MobileScene)] = []
        var deleted = Set<UUID>()
        for (id, record) in merged.scenes {
            guard let uuid = UUID(uuidString: id) else { continue }
            guard let json = record.value else { deleted.insert(uuid); continue }
            if let scene = try? JSONDecoder().decode(MobileScene.self, from: json) { upserts.append((record.modifiedAt, scene)) }
        }
        upserts.sort { ($0.at, $0.scene.id.uuidString) < ($1.at, $1.scene.id.uuidString) }
        scenes.applySynced(upserts: upserts.map(\.scene), deleted: deleted)
        ledger.replace(with: merged)
    }

    /// Before this device's first sync, a copy of the five stores as they are, in a separate key.
    private func backupBeforeFirstSync() {
        guard defaults.object(forKey: Self.backupKey) == nil else { return }
        var backup: [String: Any] = [:]
        for key in [FavoritesStore.defaultsKey, KeepOnStore.defaultsKey, RoomAssignments.defaultsKey, SceneStore.defaultsKey,
                    LightAliasStore.defaultsKey] {
            if let value = defaults.object(forKey: key) { backup[key] = value }
        }
        defaults.set(backup, forKey: Self.backupKey)
        Self.log.info("sync: saved a backup of the stores before the first sync")
    }
}
