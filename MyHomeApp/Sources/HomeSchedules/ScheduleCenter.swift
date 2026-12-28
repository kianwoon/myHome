import Combine
import Foundation

/// A device or named light group whose schedules are to be read.
public struct ScheduleOwner: Hashable, Sendable {
    public struct Member: Hashable, Sendable {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public let id: String
    public let name: String
    public let room: String?
    public let note: String?
    public let homeNetworkOnly: Bool
    public let members: [Member]

    public init(id: String, name: String, room: String?, note: String? = nil, homeNetworkOnly: Bool = false,
                members: [Member]) {
        self.id = id
        self.name = name
        self.room = room
        self.note = note
        self.homeNetworkOnly = homeNetworkOnly
        self.members = members
    }
}

/// What an app provides: its devices, and how each one's schedules are read and changed.
@MainActor
public protocol ScheduleHost: AnyObject {
    var scheduleOwners: [ScheduleOwner] { get }
    /// How many devices are read side by side.
    var scheduleReadsAtOnce: Int { get }
    /// Nil when the device did not answer; an empty list only when it said it has none.
    func readSchedules(memberID: String) async -> [ScheduleSlot]?
    func setSchedule(_ handle: String, memberID: String, enabled: Bool) async -> ScheduleOutcome
    func removeSchedule(_ handle: String, memberID: String) async -> ScheduleOutcome
    /// Tuya devices are edited in their own form, which knows their controls.
    func editLightSchedule(_ handle: String, memberID: String, _ edit: LightScheduleEdit) async -> ScheduleOutcome
}

/// Every schedule of the home as last read. One per app, shared by the Scheduler and the device pages.
@MainActor
public final class ScheduleCenter: ObservableObject {
    /// The last good read of each member, kept across launches.
    struct Snapshot: Codable, Equatable {
        var slots: [String: [ScheduleSlot]] = [:]
        var readAt: [String: Date] = [:]
        var completedAt: Date?
    }

    public struct Progress: Equatable, Sendable {
        public let done: Int
        public let total: Int
    }

    /// Schedules whose last change was not confirmed, until their device answers again.
    @Published private var failed: Set<ScheduleRow.Target> = []
    @Published public private(set) var progress: Progress?
    /// Schedules being changed, until they are read back; under their old and their new handle.
    @Published private var changing: Set<ScheduleRow.Target> = []
    /// Those among `changing` that take longer than a healthy device needs.
    @Published private var slow: Set<ScheduleRow.Target> = []
    /// Set when a change ended in a way no row can show; the page clears it.
    @Published public var notice: ScheduleNotice?
    @Published private var snapshot: Snapshot
    @Published private var missed: Set<String> = []

    private unowned let host: ScheduleHost
    private let file: URL?
    private let now: () -> Date
    private let slowAfter: Duration
    private var reading: Task<Void, Never>?
    /// The latest read started for each member. An earlier one that ends later is out of date.
    private var latestRead: [String: Int] = [:]

    /// `file` holds the last read; nil keeps it in memory only. Two healthy lights need about 12 s together.
    public init(host: ScheduleHost, file: URL?, slowAfter: Duration = .seconds(15), now: @escaping () -> Date = Date.init) {
        self.slowAfter = slowAfter
        self.host = host
        self.file = file
        self.now = now
        snapshot = file.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) } ?? Snapshot()
    }

    /// When the whole home was last asked and at least one device answered.
    public var completedAt: Date? { snapshot.completedAt }

    public var owners: [OwnerSchedules] {
        host.scheduleOwners.map { owner in
            OwnerSchedules(id: owner.id, name: owner.name, room: owner.room, note: owner.note, homeNetworkOnly: owner.homeNetworkOnly,
                           members: owner.members.map {
                ScheduleMember(id: $0.id, name: $0.name, slots: snapshot.slots[$0.id], missedLastRead: missed.contains($0.id),
                               readAt: snapshot.readAt[$0.id])
            })
        }
    }

    /// Members the last change of this row did not reach.
    public func failures(of row: ScheduleRow) -> [String] {
        row.targets.filter(failed.contains).map(\.memberID)
    }

    /// The row is being changed.
    public func isBusy(_ row: ScheduleRow) -> Bool { !changing.isDisjoint(with: row.targets) }

    /// The change takes so long that the row should say so.
    public func isSlow(_ row: ScheduleRow) -> Bool { !slow.isDisjoint(with: row.targets) }

    /// Any schedule of these devices is being changed.
    public func isBusy(memberIDs: [String]) -> Bool {
        changing.contains { memberIDs.contains($0.memberID) }
    }

    // MARK: - Reading

    /// Reads the whole home. A call during a read joins it.
    public func refresh() async {
        if let reading { return await reading.value }
        let task = Task { await readAll() }
        reading = task
        await task.value
        reading = nil
    }

    /// True when every one of them answered. Shown together, so the lights of a group never look split halfway.
    @discardableResult
    public func refresh(memberIDs: [String]) async -> Bool {
        var answers: [Answer] = []
        for id in memberIDs { answers.append(await ask(id)) }
        answers.forEach(take)
        persist()
        return missed.isDisjoint(with: memberIDs)
    }

    /// Devices the home gains while it is being read are read too.
    private func readAll() async {
        defer { progress = nil }
        var asked: Set<String> = []
        while true {
            let ids = host.scheduleOwners.flatMap(\.members).map(\.id).filter { !asked.contains($0) }
            guard !ids.isEmpty else { break }
            progress = Progress(done: asked.count, total: asked.count + ids.count)
            asked.formUnion(ids)
            await readSideBySide(ids)
        }
        guard !asked.isSubset(of: missed) else { return }
        snapshot.completedAt = now()
        persist()
    }

    private func readSideBySide(_ ids: [String]) async {
        var waiting = ids.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<max(1, host.scheduleReadsAtOnce) {
                guard let id = waiting.next() else { break }
                group.addTask { await self.readOne(id) }
            }
            while await group.next() != nil {
                if let id = waiting.next() { group.addTask { await self.readOne(id) } }
            }
        }
    }

    /// A device being changed is read back by that change.
    private func readOne(_ id: String) async {
        if !isBusy(memberIDs: [id]) { take(await ask(id)) }
        progress = progress.map { Progress(done: $0.done + 1, total: $0.total) }
    }

    private struct Answer {
        let id: String
        let ticket: Int
        let slots: [ScheduleSlot]?
    }

    private func ask(_ id: String) async -> Answer {
        let ticket = latestRead[id, default: 0] + 1
        latestRead[id] = ticket
        return Answer(id: id, ticket: ticket, slots: await host.readSchedules(memberID: id))
    }

    private func take(_ answer: Answer) {
        if latestRead[answer.id] == answer.ticket { store(answer.slots, for: answer.id) }
    }

    /// A read without an answer keeps the earlier one and says so.
    private func store(_ slots: [ScheduleSlot]?, for id: String) {
        guard let slots else {
            missed.insert(id)
            return
        }
        missed.remove(id)
        failed = failed.filter { $0.memberID != id }
        snapshot.slots[id] = slots
        snapshot.readAt[id] = now()
    }

    private func persist() {
        guard let file, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: file, options: .atomic)
    }

    // MARK: - Changing

    public func setEnabled(_ row: ScheduleRow, _ enabled: Bool) async {
        await change(row, to: { $0.with(enabled: enabled) }) {
            await self.host.setSchedule($0.handle, memberID: $0.memberID, enabled: enabled)
        }
    }

    public func remove(_ row: ScheduleRow) async {
        await change(row, to: { _ in nil }) { await self.host.removeSchedule($0.handle, memberID: $0.memberID) }
    }

    /// Edits the schedule in every light behind the row.
    public func editLight(_ row: ScheduleRow, _ edit: LightScheduleEdit) async {
        await change(row, to: { $0.with(edit) }) {
            await self.host.editLightSchedule($0.handle, memberID: $0.memberID, edit)
        }
    }

    /// One device's part of a change.
    private struct Attempt {
        let target: ScheduleRow.Target
        /// What the device should hold now; nil = the schedule is gone.
        let wanted: ScheduleSlot?
        let outcome: ScheduleOutcome

        /// Where the schedule is found from now on.
        var newTarget: ScheduleRow.Target {
            guard case .confirmed(let handle?) = outcome else { return target }
            return ScheduleRow.Target(memberID: target.memberID, handle: handle)
        }
    }

    /// Changes every member of the row, one after another, then shows what each device now holds. A confirmed
    /// change stands even when that last read gets no answer. `to` nil = the schedule is gone.
    private func change(_ row: ScheduleRow, to changed: (ScheduleSlot) -> ScheduleSlot?,
                        _ write: (ScheduleRow.Target) async -> ScheduleOutcome) async {
        guard row.editable, !isBusy(row) else { return }
        var held = Set(row.targets)
        changing.formUnion(held)
        let watch = watchForSlow(held)
        defer {
            watch.cancel()
            changing.subtract(held)
            slow.subtract(held)
        }
        var attempts: [Attempt] = []
        for target in row.targets {
            let wanted = slot(target).flatMap(changed)
            let attempt = Attempt(target: target, wanted: wanted, outcome: await write(target))
            attempts.append(attempt)
            held.insert(attempt.newTarget)
            changing.insert(attempt.newTarget)
        }
        attempts.forEach(apply)
        await refresh(memberIDs: row.targets.map(\.memberID))
        report(attempts, of: row)
    }

    private func watchForSlow(_ targets: Set<ScheduleRow.Target>) -> Task<Void, Never> {
        Task {
            try? await Task.sleep(for: slowAfter)
            if !Task.isCancelled { slow.formUnion(targets) }
        }
    }

    private func slot(_ target: ScheduleRow.Target) -> ScheduleSlot? {
        snapshot.slots[target.memberID]?.first { $0.handle == target.handle }
    }

    private func apply(_ attempt: Attempt) {
        guard case .confirmed = attempt.outcome else { return }
        let target = attempt.target
        snapshot.slots[target.memberID] = snapshot.slots[target.memberID]?
            .compactMap { $0.handle == target.handle ? attempt.wanted?.with(handle: attempt.newTarget.handle) : $0 }
    }

    // MARK: - What did not work

    /// On the row while its schedule is still there; as a notice when it is not, or schedules were lost.
    private func report(_ attempts: [Attempt], of row: ScheduleRow) {
        let open = attempts.filter { !isDone($0) }
        failed.formUnion(open.map(\.target).filter { slot($0) != nil })
        let names = Dictionary(host.scheduleOwners.flatMap(\.members).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var outdated: [String] = [], lost: [ScheduleMember] = []
        for attempt in open {
            let id = attempt.target.memberID, name = names[id] ?? row.ownerName
            if case .lost(let held) = attempt.outcome {
                lost.append(ScheduleMember(id: id, name: name, slots: held))
            } else if slot(attempt.target) == nil {
                outdated.append(name)
            }
        }
        if !outdated.isEmpty || !lost.isEmpty { notice = ScheduleNotice(outdated: outdated, lost: lost) }
    }

    /// Confirmed, or found done by the read that followed: a write without a confirmation may still have landed.
    private func isDone(_ attempt: Attempt) -> Bool {
        switch attempt.outcome {
        case .confirmed: return true
        case .lost: return false
        case .outdated, .unconfirmed: break
        }
        guard !missed.contains(attempt.target.memberID) else { return false }
        guard let wanted = attempt.wanted else { return attempt.outcome == .unconfirmed && slot(attempt.target) == nil }
        if let now = slot(attempt.target) { return now.isSame(as: wanted) }
        return snapshot.slots[attempt.target.memberID]?.contains { $0.isSame(as: wanted) } ?? false
    }
}
