// baseline-guard:allow new source file, no prior baseline
// The user's scenes, persisted as one JSON blob in UserDefaults (same store
// the other settings use). The key is defined once, in AppSettings.
import Combine
import Foundation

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

    /// `announceDelay` 0 announces immediately (tests); otherwise a burst of
    /// renames (typing a name) is announced once, after it goes quiet.
    public init(defaults: UserDefaults = .standard, announceDelay: TimeInterval = AppSettings.defaultSceneAnnounceDelay) {
        self.defaults = defaults
        self.announceDelay = announceDelay
        self.scenes = Self.load(from: defaults)
    }

    public func scene(id: UUID) -> HomeScene? {
        scenes.first { $0.id == id }
    }

    @discardableResult
    public func add(_ scene: HomeScene) -> HomeScene {
        let scene = scene.clampingWaits()
        scenes.append(scene)
        persist(namesChanged: true)
        return scene
    }

    /// Replaces the stored scene with the same id; an unknown id is ignored.
    public func update(_ scene: HomeScene) {
        let scene = scene.clampingWaits()
        guard let index = scenes.firstIndex(where: { $0.id == scene.id }) else { return }
        let renamed = scenes[index].name != scene.name
        scenes[index] = scene
        persist(namesChanged: renamed)
    }

    public func delete(id: UUID) {
        guard scenes.contains(where: { $0.id == id }) else { return }
        scenes.removeAll { $0.id == id }
        persist(namesChanged: true)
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
