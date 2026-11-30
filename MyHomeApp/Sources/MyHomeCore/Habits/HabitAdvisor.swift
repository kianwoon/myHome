// baseline-guard:allow new source file, no prior baseline
// Turns the command log into routine suggestions: mines on a debounce after new
// log entries (and once at launch), publishes `suggestions`, and remembers
// dismissed ones. It never saves a scene; `accept` only hands the candidate to
// whoever shows the confirm-before-save step.
import Combine
import Foundation

/// Sets the user turned down ("don't suggest this again"), as sorted action
/// keys in Application Support/MyHome. Stable text, not hashes, so it survives relaunch.
@MainActor
public final class HabitDismissals {
    public private(set) var sets: [[String]] = []
    public let fileURL: URL?

    public init(fileURL: URL? = HabitDismissals.defaultFileURL()) {
        self.fileURL = fileURL
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode([[String]].self, from: data) else { return }
        sets = stored
    }

    public nonisolated static func defaultFileURL() -> URL? {
        BridgeClient.bundledDataDirectory()?.appendingPathComponent(AppSettings.habitDismissedFileName)
    }

    public func add(_ fingerprint: [String]) {
        guard !sets.contains(fingerprint) else { return }
        sets.append(fingerprint)
        guard let fileURL, let data = try? JSONEncoder().encode(sets) else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            AppLog.assistant.error("habit dismissals save failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

@MainActor
public final class HabitAdvisor: ObservableObject {
    @Published public private(set) var suggestions: [HabitCandidate] = []

    private let log: CommandLog
    private let dismissals: HabitDismissals
    private let configProvider: () -> HabitConfig
    private let sceneSets: () -> [[(String, DeviceCommand)]]
    private let isEnabled: () -> Bool
    private let debounce: TimeInterval
    private let maxSuggestions: Int
    private var pending: Task<Void, Never>?
    private var generation = 0
    private var subscription: AnyCancellable?

    /// `sceneSets`: the (target id, command) steps of every saved scene; a group
    /// step must use the same `SceneStep.groupTarget` id the recorder logs.
    public init(log: CommandLog, dismissals: HabitDismissals? = nil,
                config: @escaping () -> HabitConfig = { .fromDefaults() },
                sceneSets: @escaping () -> [[(String, DeviceCommand)]] = { [] },
                isEnabled: @escaping () -> Bool = { AppSettings.habitLearningEnabled() },
                debounce: TimeInterval = AppSettings.habitDebounce(),
                maxSuggestions: Int = AppSettings.habitMaxSuggestions(),
                mineAtLaunch: Bool = true) {
        self.log = log
        self.dismissals = dismissals ?? HabitDismissals()
        self.configProvider = config
        self.sceneSets = sceneSets
        self.isEnabled = isEnabled
        self.debounce = debounce
        self.maxSuggestions = maxSuggestions
        subscription = log.$entries.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.scheduleRefresh() }
        }
        if mineAtLaunch { scheduleRefresh() }
    }

    /// Mines after the debounce; a newer call replaces an older pending one.
    public func scheduleRefresh() {
        pending?.cancel()
        let delay = debounce
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * HabitAdvisor.nanosecondsPerSecond))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    /// Mines now (off the main actor) and publishes the result.
    public func refresh() async {
        generation += 1
        let mine = generation
        guard isEnabled() else {
            suggestions = []
            return
        }
        let miner = HabitMiner(config: configProvider())
        let entries = log.entries
        let scenes = sceneSets()
        let dismissed = dismissals.sets
        let found = await Task.detached(priority: .utility) { miner.mine(entries, existingSceneSets: scenes, dismissed: dismissed) }.value
        guard mine == generation else { return }
        suggestions = Array(found.prefix(maxSuggestions))
    }

    /// "Not this one": hidden now and never suggested again (nor any subset of it).
    public func dismiss(_ candidate: HabitCandidate) {
        dismissals.add(candidate.fingerprint)
        suggestions.removeAll { $0.id == candidate.id }
    }

    /// Takes the candidate off the list and hands it back; saving it as a scene is the caller's job.
    @discardableResult
    public func accept(_ candidate: HabitCandidate) -> HabitCandidate {
        suggestions.removeAll { $0.id == candidate.id }
        return candidate
    }

    // allow-hardcode: unit conversion.
    private static let nanosecondsPerSecond = 1_000_000_000.0
}
