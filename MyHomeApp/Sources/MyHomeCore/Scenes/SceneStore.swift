// baseline-guard:allow new source file, no prior baseline
// The user's scenes, persisted as one JSON blob in UserDefaults (same store
// the other settings use). The key is defined once, in AppSettings.
import Combine
import Foundation
import HomeSync

public extension AppSettings {
    // MARK: Scenes

    static let scenesKey = "homeScenes"
    /// Quiet time after the last rename before Siri is told the names changed.
    static let defaultSceneAnnounceDelay: TimeInterval = 1.5
}

@MainActor
public final class SceneStore: ObservableObject {
    @Published public private(set) var scenes: [HomeScene]
    /// Fired when the set of scene NAMES changes (Siri learns them from it);
    /// not on every keystroke in a step or phrase.
    public var onNamesChanged: (() -> Void)?

    private let defaults: UserDefaults
    private let announceDelay: TimeInterval
    private var announceTask: Task<Void, Never>?
    /// Records every edit for the sync with the user's other devices; nil = not shared.
    private let ledger: SyncLedger?
    private let coding: SharedSceneCoding

    /// `announceDelay` 0 announces immediately (tests); otherwise a burst of
    /// renames (typing a name) is announced once, after it goes quiet.
    public init(defaults: UserDefaults = .standard, announceDelay: TimeInterval = AppSettings.defaultSceneAnnounceDelay,
                ledger: SyncLedger? = nil, coding: SharedSceneCoding = SharedSceneCoding()) {
        self.defaults = defaults
        self.announceDelay = announceDelay
        self.ledger = ledger
        self.coding = coding
        self.scenes = Self.load(from: defaults)
    }

    // MARK: Sync

    /// The scene's JSON per id, as the sync file carries it.
    public var sharedScenes: [String: Data] {
        scenes.reduce(into: [:]) { $0[$1.id.uuidString] = coding.data($1) }
    }

    /// Takes scenes from a sync: new and changed ones replace or join the list (new ones at the end),
    /// deleted ones go. Saved, Siri told if names changed, but not recorded as the user's own change.
    /// A scene that says the same thing in the shared form is left as it is here.
    public func applySynced(_ live: [(id: UUID, json: Data)], deleted: Set<UUID>) {
        var updated = scenes
        for change in live {
            guard let scene = SharedSceneCoding.scene(from: change.json)?.clampingWaits(), scene.id == change.id else { continue }
            if let index = updated.firstIndex(where: { $0.id == scene.id }) {
                if coding.data(updated[index]) != change.json { updated[index] = scene }
            } else {
                updated.append(scene)
            }
        }
        updated.removeAll { deleted.contains($0.id) }
        guard updated != scenes else { return }
        let renamed = updated.map(\.name) != scenes.map(\.name)
        scenes = updated
        persist(namesChanged: renamed)
    }

    // MARK: Editing

    public func scene(id: UUID) -> HomeScene? {
        scenes.first { $0.id == id }
    }

    @discardableResult
    public func add(_ scene: HomeScene) -> HomeScene {
        let scene = scene.clampingWaits()
        scenes.append(scene)
        persist(namesChanged: true)
        ledger?.noteScene(id: scene.id, json: coding.data(scene))
        return scene
    }

    /// Replaces the stored scene with the same id; an unknown id is ignored.
    public func update(_ scene: HomeScene) {
        let scene = scene.clampingWaits()
        guard let index = scenes.firstIndex(where: { $0.id == scene.id }) else { return }
        let renamed = scenes[index].name != scene.name
        let edited = scenes[index] != scene
        scenes[index] = scene
        persist(namesChanged: renamed)
        if edited { ledger?.noteScene(id: scene.id, json: coding.data(scene)) }
    }

    public func delete(id: UUID) {
        guard scenes.contains(where: { $0.id == id }) else { return }
        scenes.removeAll { $0.id == id }
        persist(namesChanged: true)
        ledger?.noteScene(id: id, json: nil)
    }

    static func load(from defaults: UserDefaults) -> [HomeScene] {
        guard let data = defaults.data(forKey: AppSettings.scenesKey) else { return [] }
        do {
            return try JSONDecoder().decode([HomeScene].self, from: data)
        } catch {
            // Left in place (not overwritten) until the user next edits a scene.
            AppLog.control.error("scenes: stored data unreadable: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    private func persist(namesChanged: Bool) {
        do {
            defaults.set(try JSONEncoder().encode(scenes), forKey: AppSettings.scenesKey)
        } catch {
            AppLog.control.error("scenes: could not save: \(String(describing: error), privacy: .public)")
        }
        guard namesChanged else { return }
        announceTask?.cancel()
        guard announceDelay > 0 else { onNamesChanged?(); return }
        let delay = announceDelay
        announceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.onNamesChanged?()
        }
    }
}
