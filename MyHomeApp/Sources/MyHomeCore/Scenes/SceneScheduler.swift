// baseline-guard:allow new source file, no prior baseline
// Runs scenes at their trigger times. ONE timer, armed for the soonest enabled
// trigger across all scenes. The timer is never trusted: every entry point
// (launch, timer, wake from sleep, clock / timezone change, a scene edit) calls
// `evaluate`, which recomputes what is due from the clock.
//
//  * Per trigger a "mark" is persisted: the occurrence it last fired (or was
//    skipped) for. The next due occurrence is searched strictly after it, so a
//    relaunch, a wake and a timer firing together can never run one occurrence
//    twice, and a trigger never fires two occurrences in one catch-up.
//  * An occurrence missed while asleep / closed still runs if it is within the
//    grace window; older ones are skipped and logged.
//  * A new, re-enabled or re-timed trigger starts from "now": editing a time
//    in the editor must not run the scene for a time a few minutes ago.
//  * The mark is written before the run starts; runs are queued and happen one
//    at a time in occurrence order.
//  * Scenes run through SceneRunner with origin `.schedule`, which never
//    confirms and is never learned as a habit.
import Combine
import Foundation

/// What a scheduled run did: shown as a quiet line in the menu, never spoken unless configured.
public struct ScheduledRun: Equatable, Sendable {
    public let sceneId: UUID
    public let sceneName: String
    /// The trigger time it ran for.
    public let occurrence: Date
    public let result: SceneRunResult
    /// The scene has a wait and goes on after `result` (its first stage).
    public var continues = false
    /// Devices that did not answer yet and are being retried; empty once the run is over.
    public var retrying: [String] = []

    /// What is spoken when announcements are on.
    public var spokenText: String { SceneRunStart.spokenText(result, continues: continues, retrying: retrying) }

    /// Time of day of the occurrence, in the trigger's own wording ("11:30 PM").
    public func timeText(calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: occurrence)
        return SceneTrigger(hour: parts.hour ?? 0, minute: parts.minute ?? 0).timeText
    }

    /// "Good night ran at 11:30 PM — all done" / "Good night ran at 11:30 PM — Master fan didn't respond".
    public func text(calendar: Calendar) -> String {
        let when = timeText(calendar: calendar)
        // allow-hardcode: UI copy.
        if continues, let trying = SceneRunStart.retryingText(retrying) { return "\(sceneName) ran at \(when) — \(trying)" }
        if result.outcomes.isEmpty { return continues ? "\(sceneName) started at \(when), waiting" : "\(sceneName) has no steps (scheduled for \(when))" }
        if continues && result.allSent { return "\(sceneName) ran at \(when) — continues after a wait" }
        if result.allSent && result.allConfirmed { return "\(sceneName) ran at \(when) — all done" }
        let problems = CommandPhrasing.list(result.failures.map { "\($0.name) \($0.failure.phrase)" }, conjunction: "and")
        if result.allSent { return "\(sceneName) ran at \(when) — sent, not all confirmed" }
        return result.anySent ? "\(sceneName) ran at \(when) — \(problems)" : "\(sceneName) didn't run at \(when) — \(problems)"
    }
}

@MainActor
public final class SceneScheduler: ObservableObject {
    /// Arms a one-shot timer for `date`; returns how to cancel it.
    public typealias TimerFactory = (_ date: Date, _ tolerance: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> () -> Void

    @Published public private(set) var lastRun: ScheduledRun?
    /// When the armed timer will fire (nil: nothing scheduled). Shown by tests and diagnostics.
    public private(set) var nextFire: Date?
    /// Called after a scheduled run when the announce setting is on (the app speaks the outcome).
    public var onAnnounce: ((ScheduledRun) -> Void)?

    private struct Due: Equatable {
        let sceneId: UUID
        let triggerId: UUID
        let occurrence: Date
    }

    private struct Mark: Codable {
        var occurrence: Date
        var signature: String
    }

    private let store: SceneStore
    private let defaults: UserDefaults
    private let now: () -> Date
    private let calendar: () -> Calendar
    private let config: () -> SceneTriggerConfig
    private let makeTimer: TimerFactory
    private let run: (HomeScene) async -> SceneRunStart

    private var scenes: [HomeScene]
    private var cancelTimer: (() -> Void)?
    private var queue: [Due] = []
    private var drainTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    /// `calendar` is a provider (not a value) so a timezone change is seen; the app passes `{ .autoupdatingCurrent }`.
    public init(store: SceneStore, defaults: UserDefaults = .standard,
                now: @escaping () -> Date = Date.init,
                calendar: @escaping () -> Calendar = { .autoupdatingCurrent },
                config: @escaping () -> SceneTriggerConfig = { .fromDefaults() },
                makeTimer: @escaping TimerFactory = SceneScheduler.systemTimer,
                run: @escaping (HomeScene) async -> SceneRunStart) {
        self.store = store
        self.defaults = defaults
        self.now = now
        self.calendar = calendar
        self.config = config
        self.makeTimer = makeTimer
        self.run = run
        self.scenes = store.scenes
    }

    /// The app's wiring: every scheduled run goes through SceneRunner with origin `.schedule`.
    public convenience init(store: SceneStore, executor: SceneStepExecuting, defaults: UserDefaults = .standard,
                            now: @escaping () -> Date = Date.init,
                            calendar: @escaping () -> Calendar = { .autoupdatingCurrent },
                            config: @escaping () -> SceneTriggerConfig = { .fromDefaults() },
                            makeTimer: @escaping TimerFactory = SceneScheduler.systemTimer) {
        self.init(store: store, defaults: defaults, now: now, calendar: calendar, config: config, makeTimer: makeTimer,
                  // Returns after the first stage: the rest goes on in the registry, so this loop never blocks on it.
                  run: { scene in
                      await SceneRunRegistry.shared.start(scene, runner: SceneRunner(executor: executor), origin: .schedule)
                  })
    }

    /// Begins watching the scene store and evaluates once (launch catch-up).
    public func start() {
        // $scenes publishes BEFORE the property changes: use the value it hands over.
        store.$scenes.dropFirst().sink { [weak self] scenes in self?.evaluate(scenes) }.store(in: &cancellables)
        evaluate(store.scenes)
    }

    public func stop() {
        cancellables.removeAll()
        cancelTimer?()
        cancelTimer = nil
        nextFire = nil
    }

    /// The Mac woke from sleep (the app passes NSWorkspace.didWakeNotification).
    public func systemDidWake() {
        AppLog.control.notice("scene triggers: re-evaluating after wake")
        evaluate(scenes)
    }

    /// The clock or timezone changed (NSSystemClockDidChange / NSSystemTimeZoneDidChange).
    public func clockDidChange() {
        AppLog.control.notice("scene triggers: re-evaluating after a clock or timezone change")
        evaluate(scenes)
    }

    /// Resolves when every queued scheduled run has finished (tests).
    public func settle() async {
        while let task = drainTask { await task.value }
    }

    // MARK: Evaluate

    /// Finds what is due, marks it, queues it, and re-arms the timer for the next occurrence.
    public func evaluate(_ current: [HomeScene]) {
        scenes = current
        let nowDate = now()
        let calendar = calendar()
        let settings = config()
        var marks = loadMarks()
        var changed = false
        var live = Set<String>()
        var due: [Due] = []

        for scene in current {
            for trigger in scene.triggers {
                let key = trigger.id.uuidString
                guard trigger.enabled, !trigger.weekdays.isEmpty else { continue }
                live.insert(key)
                guard let mark = marks[key], mark.signature == trigger.signature else {
                    // New, re-enabled or re-timed: counts from now.
                    marks[key] = Mark(occurrence: nowDate, signature: trigger.signature)
                    changed = true
                    continue
                }
                let windowStart = nowDate.addingTimeInterval(-settings.grace)
                if let occurrence = trigger.nextOccurrence(after: max(mark.occurrence, windowStart), calendar: calendar), occurrence <= nowDate {
                    due.append(Due(sceneId: scene.id, triggerId: trigger.id, occurrence: occurrence))
                    marks[key]?.occurrence = occurrence
                    changed = true
                } else if let missed = trigger.nextOccurrence(after: mark.occurrence, calendar: calendar), missed <= windowStart {
                    AppLog.control.notice("scene triggers: skipped a missed run (older than the grace window)")
                    marks[key]?.occurrence = nowDate
                    changed = true
                }
            }
        }
        for key in marks.keys where !live.contains(key) {
            marks[key] = nil
            changed = true
        }
        if changed { saveMarks(marks) }

        if !due.isEmpty {
            queue.append(contentsOf: due.sorted { $0.occurrence < $1.occurrence })
            drain()
        }
        arm(after: nowDate, calendar: calendar, slack: settings.timerSlack)
    }

    private func arm(after date: Date, calendar: Calendar, slack: TimeInterval) {
        cancelTimer?()
        cancelTimer = nil
        nextFire = nil
        let soonest = scenes.compactMap { $0.nextRun(after: date, calendar: calendar) }.min()
        guard let soonest else { return }
        let fireAt = soonest.addingTimeInterval(slack)
        nextFire = soonest
        cancelTimer = makeTimer(fireAt, slack) { [weak self] in
            guard let self else { return }
            self.evaluate(self.scenes)
        }
    }

    // MARK: Run

    private func drain() {
        guard drainTask == nil else { return }
        drainTask = Task { [weak self] in
            while let self, !self.queue.isEmpty {
                let item = self.queue.removeFirst()
                await self.perform(item)
            }
            self?.drainTask = nil
        }
    }

    private func perform(_ due: Due) async {
        // The scene may have changed or gone since it was queued.
        guard let scene = scenes.first(where: { $0.id == due.sceneId }),
              scene.triggers.contains(where: { $0.id == due.triggerId && $0.enabled }) else {
            AppLog.control.notice("scene triggers: scene or trigger gone before its run; skipped")
            return
        }
        guard scene.steps.contains(where: { !$0.isWait }) else {
            AppLog.control.notice("scene triggers: scene has no steps; skipped")
            return
        }
        AppLog.control.notice("scene triggers: running a scheduled scene steps=\(scene.steps.count, privacy: .public)")
        let started = await run(scene)
        let result = started.first
        let first = ScheduledRun(sceneId: scene.id, sceneName: scene.displayName, occurrence: due.occurrence, result: result,
                                 continues: started.continues, retrying: started.retrying)
        lastRun = first
        AppLog.control.notice("scene triggers: scheduled run sent=\(result.sentCount, privacy: .public) of \(result.outcomes.count, privacy: .public)")
        if config().announce { onAnnounce?(first) }
        if let rest = started.rest { followUp(first, rest: rest) }
    }

    /// The menu line says how the whole run ended once its waits and retries are over; that is spoken only when a
    /// device the first announcement called "still trying" never answered. A stopped or replaced run is left as it was.
    private func followUp(_ first: ScheduledRun, rest: Task<SceneRunResult, Never>) {
        Task { [weak self] in
            let whole = await rest.value
            guard let self, !rest.isCancelled, self.lastRun == first else { return }
            let finished = ScheduledRun(sceneId: first.sceneId, sceneName: first.sceneName, occurrence: first.occurrence, result: whole)
            self.lastRun = finished
            if self.config().announce, whole.stillFailedText(of: first.retrying) != nil { self.onAnnounce?(finished) }
        }
    }

    // MARK: Persistence

    private func loadMarks() -> [String: Mark] {
        guard let data = defaults.data(forKey: AppSettings.sceneTriggerMarksKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Mark].self, from: data)) ?? [:]
    }

    private func saveMarks(_ marks: [String: Mark]) {
        guard let data = try? JSONEncoder().encode(marks) else { return }
        defaults.set(data, forKey: AppSettings.sceneTriggerMarksKey)
    }

    // MARK: System timer

    /// A one-shot Foundation timer on the main run loop, tolerant by `tolerance`.
    public nonisolated static func systemTimer(_ date: Date, _ tolerance: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> () -> Void {
        nonisolated(unsafe) let fire = fire
        let timer = Timer(fire: date, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { fire() }
        }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        nonisolated(unsafe) let handle = timer
        return { handle.invalidate() }
    }
}
