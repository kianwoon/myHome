import Foundation

/// The timers of one light, or of every light in a group, as one list. A timer stored alike in several lights is
/// listed once, and each light keeps the timers that only it holds.
public struct SharedLightTimers {
    public typealias Timer = DeviceStore.BriturnTimer

    /// One light's own timers, as read.
    public struct Stored {
        public let lightID: String
        public let timers: [Timer]

        public init(lightID: String, timers: [Timer]) {
            self.lightID = lightID
            self.timers = timers
        }
    }

    /// The lights that were read.
    public let lightIDs: [String]
    public private(set) var timers: [Timer] = []
    private var holders: [Timer.ID: Set<String>] = [:]
    /// What each light holds, as read here or as written since.
    private var held: [String: [Timer]]

    public init(_ stored: [Stored]) {
        lightIDs = stored.map(\.lightID)
        held = Dictionary(stored.map { ($0.lightID, $0.timers) }, uniquingKeysWith: { first, _ in first })
        for light in stored { add(light) }
    }

    /// A light may hold the same timer twice, so each listed timer takes at most one of a light's own.
    private mutating func add(_ light: Stored) {
        for timer in light.timers {
            if let same = timers.first(where: { $0.isAlike(timer) && holders[$0.id]?.contains(light.lightID) == false }) {
                holders[same.id]?.insert(light.lightID)
            } else {
                timers.append(timer)
                holders[timer.id] = [light.lightID]
            }
        }
    }

    /// How many lights hold this timer. A new one is meant for all of them.
    public func holderCount(_ timer: Timer) -> Int { holders[timer.id]?.count ?? lightIDs.count }

    /// What one light should hold once the list was edited to `edited`: its own timers as they are there, and the new ones.
    public func timers(of lightID: String, in edited: [Timer]) -> [Timer] {
        edited.filter { holders[$0.id]?.contains(lightID) ?? true }
    }

    /// The lights whose timers differ once the list was edited to `edited`, each with all it should hold.
    /// The order a light stores them in does not matter.
    func changes(for edited: [Timer]) -> [Stored] {
        lightIDs.compactMap { id in
            let wanted = timers(of: id, in: edited)
            var left = held[id] ?? []
            for timer in wanted {
                guard let same = left.firstIndex(where: timer.isAlike) else { return Stored(lightID: id, timers: wanted) }
                left.remove(at: same)
            }
            return left.isEmpty ? nil : Stored(lightID: id, timers: wanted)
        }
    }

    mutating func wrote(_ light: Stored) { held[light.lightID] = light.timers }

    /// Whether every light has a slot left for one more timer.
    public func hasRoom(in edited: [Timer]) -> Bool {
        lightIDs.allSatisfy { timers(of: $0, in: edited).count < Timer.slotsPerLight }
    }
}

extension DeviceStore.BriturnTimer {
    /// The six slots of a Briturn light's own timer table.
    public static let slotsPerLight = 6

    /// The same schedule, whichever light holds it. The colour counts only for a colour timer.
    func isAlike(_ other: Self) -> Bool {
        time == other.time && Set(days) == Set(other.days) && action == other.action && paused == other.paused
            && (action != "colour" || (r == other.r && g == other.g && b == other.b))
    }
}

extension DeviceStore {
    /// Reads every light side by side; nil when none answered. A silent light takes many seconds to be given up,
    /// so `soFar` gets the list each time one more light has answered.
    public func loadTimers(of lights: [Device], soFar: (SharedLightTimers) -> Void = { _ in }) async -> SharedLightTimers? {
        await withTaskGroup(of: String?.self) { group in
            for light in lights {
                group.addTask { await self.loadBriturnTimers(for: light) ? light.id : nil }
            }
            var read: [String: [BriturnTimer]] = [:]
            var shared: SharedLightTimers?
            for await answered in group {
                guard let id = answered else { continue }
                read[id] = briturnTimers[id] ?? []
                let list = SharedLightTimers(lights.compactMap { light in
                    read[light.id].map { .init(lightID: light.id, timers: $0) }
                })
                soFar(list)
                shared = list
            }
            return shared
        }
    }

    /// Writes each light its own timers as edited. A light whose timers stay the same, or that was not read, is left alone.
    /// Side by side, so every write is queued at its light before a read that starts later. True when all took theirs;
    /// `shared` then knows which did, and saving again writes only the others.
    public func saveTimers(_ edited: [BriturnTimer], from shared: inout SharedLightTimers, to lights: [Device]) async -> Bool {
        let changes = shared.changes(for: edited)
        let written = await withTaskGroup(of: String?.self) { group in
            for change in changes {
                guard let light = lights.first(where: { $0.id == change.lightID }) else { continue }
                group.addTask { await self.saveBriturnTimers(light, timers: change.timers) ? light.id : nil }
            }
            return await group.reduce(into: Set<String>()) { ids, id in if let id { ids.insert(id) } }
        }
        for change in changes where written.contains(change.lightID) { shared.wrote(change) }
        return written.count == changes.count
    }
}
