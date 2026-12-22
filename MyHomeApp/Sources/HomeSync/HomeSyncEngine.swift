import Combine
import Foundation
import os

/// Where the sync file's name and the quiet time before a sync come from: two keys of the app's
/// Info.plist. Nothing is assumed when a key is missing: sync is then unavailable. Every app must
/// name the same file, or they would not find each other's.
public struct SyncConfig: Equatable {
    public static let fileNameKey = "MyHomeSyncFileName"
    public static let debounceKey = "MyHomeSyncDebounceSeconds"

    public let fileName: String
    public let debounceSeconds: TimeInterval

    public init?(info: [String: Any]?) {
        guard let name = info?[Self.fileNameKey] as? String, !name.isEmpty,
              let debounce = (info?[Self.debounceKey] as? NSNumber)?.doubleValue, debounce >= 0 else { return nil }
        fileName = name
        debounceSeconds = debounce
    }
}

/// The app's own stores, as the engine sees them. An app reports only what it holds: anything it has
/// no store for stays in the ledger and is passed on untouched.
@MainActor
public protocol SyncStores: AnyObject {
    /// What the stores hold right now.
    func syncState() -> SyncLocalState
    /// Puts the merged result in the stores, without counting it as a local edit.
    func applySynced(_ merged: SyncDocument)
    /// The UserDefaults keys of the stores, copied once before the first sync.
    var syncBackupKeys: [String] { get }
}

/// Keeps the user's stores in step with their other devices through one JSON file in a folder the user
/// picked in iCloud Drive (a bookmark; no iCloud entitlement). Shared by the iPhone, iPad and Mac apps.
/// Each round: coordinated read -> `SyncMerge.plan` -> apply to the local stores -> coordinated write (only
/// if the merge changed the file). Any trouble reading skips the round and leaves this device untouched.
@MainActor
public final class HomeSyncEngine: ObservableObject {
    /// Why the last round did not complete, in the words the screen shows.
    public enum Failure: String, CaseIterable {
        case folderUnavailable, couldntRead, couldntWrite, waitingForICloud
    }

    public static let bookmarkKey = "myhome.sync.folderBookmark"
    public static let folderNameKey = "myhome.sync.folderName"
    public static let lastSyncedKey = "myhome.sync.lastSynced"
    public static let backupKey = "myhome.sync.backup"

    @Published public private(set) var folderName: String?
    @Published public private(set) var lastSynced: Date?
    @Published public private(set) var failure: Failure?
    @Published public private(set) var isSyncing = false

    private let config: SyncConfig
    private let defaults: UserDefaults
    private let ledger: SyncLedger
    private let stores: SyncStores
    private var debounceTask: Task<Void, Never>?
    private var rerunRequested = false
    private var observer: NSObjectProtocol?
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "sync")

    public var isChosen: Bool { defaults.data(forKey: Self.bookmarkKey) != nil }

    public init(config: SyncConfig, ledger: SyncLedger, stores: SyncStores, defaults: UserDefaults = .standard) {
        self.config = config
        self.defaults = defaults
        self.ledger = ledger
        self.stores = stores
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

    // iOS: .minimalBookmark as in Apple's "Providing access to directories"; it has no .withSecurityScope.
    // Mac: the app is not sandboxed, so a plain bookmark is enough.
    #if os(macOS)
    private static let bookmarkOptions: URL.BookmarkCreationOptions = []
    #else
    private static let bookmarkOptions: URL.BookmarkCreationOptions = .minimalBookmark
    #endif

    /// Opens `url` for access, runs nothing when refused. Outside a sandbox (Mac) there is no scope to
    /// open and the system answers false; the folder is then reachable as it is.
    private static func beginAccess(_ url: URL) -> (() -> Void)? {
        if url.startAccessingSecurityScopedResource() { return { url.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        return {}
        #else
        return nil
        #endif
    }

    /// The folder the user picked: remember it as a bookmark, then sync.
    public func chooseFolder(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else {
            if case .failure = result { failure = .folderUnavailable }
            return
        }
        guard let endAccess = Self.beginAccess(url) else { failure = .folderUnavailable; return }
        defer { endAccess() }
        guard let bookmark = try? url.bookmarkData(options: Self.bookmarkOptions, includingResourceValuesForKeys: nil, relativeTo: nil) else {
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
    public func stopSyncing() {
        debounceTask?.cancel()
        for key in [Self.bookmarkKey, Self.folderNameKey, Self.lastSyncedKey] { defaults.removeObject(forKey: key) }
        folderName = nil
        lastSynced = nil
        failure = nil
    }

    /// The saved folder, opened for access; a stale bookmark is saved again. Nil when it cannot be used.
    private func openFolder() -> (url: URL, endAccess: () -> Void)? {
        guard let data = defaults.data(forKey: Self.bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
              let endAccess = Self.beginAccess(url) else { return nil }
        if stale, let fresh = try? url.bookmarkData(options: Self.bookmarkOptions, includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(fresh, forKey: Self.bookmarkKey)
        }
        return (url, endAccess)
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
    public func sync() async {
        guard isChosen else { return }
        if isSyncing { rerunRequested = true; return }
        isSyncing = true
        defer { isSyncing = false }
        var retriedWrite = false
        repeat {
            rerunRequested = false
            // The file changed between our read and write (another device synced at the same time): read again, once.
            if await runRound() == .writeFailed, !retriedWrite {
                retriedWrite = true
                rerunRequested = true
            }
        } while rerunRequested && isChosen
    }

    private enum RoundResult { case done, writeFailed }

    @discardableResult
    private func runRound() async -> RoundResult {
        guard let (folder, endAccess) = openFolder() else { failure = .folderUnavailable; return .done }
        defer { endAccess() }
        backupBeforeFirstSync()
        let access = SyncFileAccess(folder: folder, fileName: config.fileName)
        let outcome = await Task.detached { access.read() }.value
        guard case .read(let remote, let conflicts, let conflictVersions, let modified) = outcome else {
            if case .notDownloaded = outcome { failure = .waitingForICloud } else { failure = .couldntRead }
            return .done
        }
        // The local side is built now, after the read, so edits made while it ran are included.
        let local = SyncMigration.localDocument(ledger: ledger.document, state: stores.syncState(), stamp: Date(), deviceID: ledger.deviceID)
        guard case .apply(let merged, let writeNeeded) = SyncMerge.plan(local: local, remote: remote, conflicts: conflicts) else {
            failure = .couldntRead
            return .done
        }
        stores.applySynced(merged)
        ledger.replace(with: merged)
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

    /// Before this device's first sync, a copy of the stores as they are, in a separate key.
    private func backupBeforeFirstSync() {
        guard defaults.object(forKey: Self.backupKey) == nil else { return }
        var backup: [String: Any] = [:]
        for key in stores.syncBackupKeys {
            if let value = defaults.object(forKey: key) { backup[key] = value }
        }
        defaults.set(backup, forKey: Self.backupKey)
        Self.log.info("sync: saved a backup of the stores before the first sync")
    }
}

public extension SyncDocument {
    /// The merged scenes for a store: the live ones oldest change first (so new ones join in a stable
    /// order) and the ids of the deleted ones. A key that is not a scene id is left out.
    var sceneChanges: (live: [(id: UUID, json: Data)], deleted: Set<UUID>) {
        var live: [(at: Date, id: UUID, json: Data)] = []
        var deleted = Set<UUID>()
        for (key, record) in scenes {
            guard let id = UUID(uuidString: key) else { continue }
            if let json = record.value { live.append((record.modifiedAt, id, json)) } else { deleted.insert(id) }
        }
        live.sort { ($0.at, $0.id.uuidString) < ($1.at, $1.id.uuidString) }
        return (live.map { ($0.id, $0.json) }, deleted)
    }
}
