// baseline-guard:allow new source file, no prior baseline
// Tracks the scene runs that are still going: one per scene id. A scene with a
// "Wait" step goes on after `start` returns, so something has to own the rest
// of it: this registry holds that task, lets a re-run cancel the previous run
// of the same scene, lets the Stop button cancel one, and publishes which
// scenes are running and which are in a wait (so every view and every entry
// point, voice, Siri, the scheduler, sees the same state).
import Foundation

@MainActor
public final class SceneRunRegistry: ObservableObject {
    /// The app-wide registry (voice, agent, Siri, scheduler and the buttons share it).
    public static let shared = SceneRunRegistry()

    /// A scene's current wait: its length and when it ends (views count down to `until`).
    public struct Wait: Equatable, Sendable {
        public let seconds: Int
        public let until: Date
    }

    private struct Entry {
        let token: UUID
        let first: Task<SceneRunStart, Never>
        var rest: Task<SceneRunResult, Never>?
    }

    @Published public private(set) var runningIds = Set<UUID>()
    @Published public private(set) var waits: [UUID: Wait] = [:]
    private var entries: [UUID: Entry] = [:]
    /// Told when a device the first answer called "still trying" never answered ("Fan didn't respond"), with what
    /// started the scene. Not called for a stopped run.
    public var onRetryFailed: ((String, CommandOrigin) -> Void)?

    public init() {}

    public func isRunning(_ sceneId: UUID) -> Bool { runningIds.contains(sceneId) }

    /// The scene's wait in progress, nil when it is not waiting.
    public func waitState(_ sceneId: UUID) -> Wait? { waits[sceneId] }

    /// Stops the scene's run: a wait ends at once and every step not yet sent is skipped.
    public func cancel(_ sceneId: UUID) {
        guard let entry = entries.removeValue(forKey: sceneId) else { return }
        entry.first.cancel()
        entry.rest?.cancel()
        runningIds.remove(sceneId)
        waits[sceneId] = nil
    }

    /// Runs the scene's first stage and returns; the rest (after a wait) stays
    /// registered until it finishes. A run of the same scene still going is cancelled first.
    public func start(_ scene: HomeScene, runner: SceneRunner, origin: CommandOrigin) async -> SceneRunStart {
        cancel(scene.id)
        let id = scene.id
        let token = UUID()
        let first = Task { @MainActor [weak self] in
            await runner.start(scene, origin: origin) { seconds in self?.waitChanged(id, token: token, seconds: seconds) }
        }
        entries[id] = Entry(token: token, first: first, rest: nil)
        runningIds.insert(id)
        let started = await first.value
        guard let rest = started.rest else {
            finish(id, token: token)
            return started
        }
        // Superseded (re-run or Stop) while the first stage was ending: the rest must not go on.
        guard entries[id]?.token == token else {
            rest.cancel()
            return started
        }
        entries[id]?.rest = rest
        Task { @MainActor [weak self] in
            let whole = await rest.value
            guard let self, self.entries[id]?.token == token else { return }
            self.finish(id, token: token)
            if let text = whole.stillFailedText(of: started.retrying) { self.onRetryFailed?(text, origin) }
        }
        return started
    }

    private func waitChanged(_ id: UUID, token: UUID, seconds: Int?) {
        guard entries[id]?.token == token else { return }
        waits[id] = seconds.map { Wait(seconds: $0, until: Date().addingTimeInterval(TimeInterval($0))) }
    }

    /// Clears the entry only while it is still this run's (a newer run of the scene keeps its own).
    private func finish(_ id: UUID, token: UUID) {
        guard entries[id]?.token == token else { return }
        entries[id] = nil
        runningIds.remove(id)
        waits[id] = nil
    }
}
