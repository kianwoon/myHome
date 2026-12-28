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
    /// True only when the change was confirmed.
    func setSchedule(_ handle: String, memberID: String, enabled: Bool) async -> Bool
    func removeSchedule(_ handle: String, memberID: String) async -> Bool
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
    @Published public private(set) var busyRows: Set<String> = []
    @Published private var snapshot: Snapshot
    @Published private var missed: Set<String> = []

    private unowned let host: ScheduleHost
    private let file: URL?
    private let now: () -> Date
    private var reading: Task<Void, Never>?
    /// The latest read started for each member. An earlier one that ends later is out of date.
    private var latestRead: [String: Int] = [:]

    /// `file` holds the last read; nil keeps it in memory only.
    public init(host: ScheduleHost, file: URL?, now: @escaping () -> Date = Date.init) {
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

    // MARK: - Reading

    /// Reads the whole home. A call during a read joins it.
    public func refresh() async {
        if let reading { return await reading.value }
        let task = Task { await readAll() }
        reading = task
        await task.value
        reading = nil
    }

    /// True when every one of them answered.
    @discardableResult
    public func refresh(memberIDs: [String]) async -> Bool {
        for id in memberIDs { await read(id) }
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

    private func readOne(_ id: String) async {
        await read(id)
        progress = progress.map { Progress(done: $0.done + 1, total: $0.total) }
    }

    private func read(_ id: String) async {
        let ticket = latestRead[id, default: 0] + 1
        latestRead[id] = ticket
        let slots = await host.readSchedules(memberID: id)
        if latestRead[id] == ticket { store(slots, for: id) }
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

    /// Changes every member of the row, one after another, then shows what each device now holds. A confirmed
    /// change stands even when that last read gets no answer. `to` nil = the schedule is gone.
    private func change(_ row: ScheduleRow, to changed: (ScheduleSlot) -> ScheduleSlot?,
                        _ write: (ScheduleRow.Target) async -> Bool) async {
        guard row.editable, busyRows.insert(row.id).inserted else { return }
        defer { busyRows.remove(row.id) }
        var unconfirmed: [ScheduleRow.Target] = []
        for target in row.targets {
            if await write(target) { apply(changed, to: target) } else { unconfirmed.append(target) }
        }
        await refresh(memberIDs: row.targets.map(\.memberID))
        // A write without a confirmation may still have landed: the read decides.
        failed.formUnion(unconfirmed.filter { slot($0) != slot($0).flatMap(changed) || missed.contains($0.memberID) })
    }

    private func slot(_ target: ScheduleRow.Target) -> ScheduleSlot? {
        snapshot.slots[target.memberID]?.first { $0.handle == target.handle }
    }

    private func apply(_ changed: (ScheduleSlot) -> ScheduleSlot?, to target: ScheduleRow.Target) {
        snapshot.slots[target.memberID] = snapshot.slots[target.memberID]?
            .compactMap { $0.handle == target.handle ? changed($0) : $0 }
    }
}
