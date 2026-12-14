import Foundation
import os

/// The user's scenes, persisted as one JSON blob in UserDefaults. Owned by
/// `HomeServices`, so the Scenes tab, the Home strip and Siri share it.
@MainActor
final class SceneStore: ObservableObject {
    static let defaultsKey = "myhome.scenes"
    /// Quiet time after the last rename before Siri is told the names changed.
    static let defaultAnnounceDelay: TimeInterval = 1.5

    @Published private(set) var scenes: [MobileScene]
    /// Fired when the set of scene NAMES changes (Siri learns them from it),
    /// not on every keystroke in a step.
    var onNamesChanged: (() -> Void)?

    private let defaults: UserDefaults
    private let announceDelay: TimeInterval
    private var announceTask: Task<Void, Never>?
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "scenes")

    /// `announceDelay` 0 announces immediately (tests); otherwise a burst of
    /// renames (typing a name) is announced once, after it goes quiet.
    init(defaults: UserDefaults = .standard, announceDelay: TimeInterval = SceneStore.defaultAnnounceDelay) {
        self.defaults = defaults
        self.announceDelay = announceDelay
        scenes = Self.load(from: defaults)
    }

    func scene(id: UUID) -> MobileScene? { scenes.first { $0.id == id } }

    /// An empty scene for the "New scene" cards, with the first of the theme's icons no scene uses yet
    /// (the default icon once all are used).
    func makeNewScene() -> MobileScene {
        let m = GlowTheme.metrics.scene
        let used = Set(scenes.map { $0.icon ?? m.defaultIcon })
        return MobileScene(icon: m.icons.first { !used.contains($0) } ?? m.defaultIcon)
    }

    func add(_ scene: MobileScene) {
        scenes.append(scene)
        persist(namesChanged: true)
    }

    /// Replaces the stored scene with the same id; an unknown id is ignored.
    func update(_ scene: MobileScene) {
        guard let index = scenes.firstIndex(where: { $0.id == scene.id }) else { return }
        let renamed = scenes[index].displayName != scene.displayName
        scenes[index] = scene
        persist(namesChanged: renamed)
    }

    func delete(id: UUID) {
        guard scenes.contains(where: { $0.id == id }) else { return }
        scenes.removeAll { $0.id == id }
        persist(namesChanged: true)
    }

    /// Moves scenes like `List.onMove`.
    func move(from source: IndexSet, to destination: Int) {
        scenes.move(fromOffsets: source, toOffset: destination)
        persist(namesChanged: false)
    }

    /// Unreadable data is logged and left in place (not overwritten) until the user next edits a scene.
    static func load(from defaults: UserDefaults) -> [MobileScene] {
        guard let data = defaults.data(forKey: defaultsKey) else { return [] }
        do {
            return try JSONDecoder().decode([MobileScene].self, from: data)
        } catch {
            log.error("scenes: stored data unreadable: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    private func persist(namesChanged: Bool) {
        do {
            defaults.set(try JSONEncoder().encode(scenes), forKey: Self.defaultsKey)
        } catch {
            Self.log.error("scenes: could not save: \(String(describing: error), privacy: .public)")
        }
        guard namesChanged else { return }
        announceTask?.cancel()
        guard announceDelay > 0 else { onNamesChanged?(); return }
        let delay = announceDelay
        announceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.onNamesChanged?()
        }
    }
}
