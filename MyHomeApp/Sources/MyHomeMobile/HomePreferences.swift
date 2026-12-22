import Foundation
import HomeSync

/// Which devices / light groups the user starred. Keys are `HomeItem.key`
/// values (kind-prefixed, so a device and a group can never collide).
@MainActor
final class FavoritesStore: ObservableObject {
    static let defaultsKey = "myhome.favorites"

    @Published private(set) var keys: Set<String>
    private let defaults: UserDefaults
    private let ledger: SyncLedger

    init(defaults: UserDefaults = .standard, ledger: SyncLedger? = nil) {
        self.defaults = defaults
        self.ledger = ledger ?? SyncLedger(defaults: defaults)
        keys = Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    func contains(_ key: String) -> Bool { keys.contains(key) }

    func toggle(_ key: String) {
        if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
        defaults.set(keys.sorted(), forKey: Self.defaultsKey)
        ledger.noteFavorite(key, on: keys.contains(key))
    }

    /// Takes the merged set from a sync: saved, but not recorded as the user's own change.
    func applySynced(_ merged: Set<String>) {
        guard merged != keys else { return }
        keys = merged
        defaults.set(keys.sorted(), forKey: Self.defaultsKey)
    }
}

/// Which devices / light groups the user marked "Keep on": bulk switch-offs skip them and a single
/// switch-off asks first. Same key type as favorites (`HomeItem.key`); the user marks them, no
/// device is named anywhere in the app.
@MainActor
final class KeepOnStore: ObservableObject {
    static let defaultsKey = "myhome.keepOn"

    @Published private(set) var keys: Set<String>
    private let defaults: UserDefaults
    private let ledger: SyncLedger

    init(defaults: UserDefaults = .standard, ledger: SyncLedger? = nil) {
        self.defaults = defaults
        self.ledger = ledger ?? SyncLedger(defaults: defaults)
        keys = Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    func contains(_ key: String) -> Bool { keys.contains(key) }

    func toggle(_ key: String) {
        if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
        defaults.set(keys.sorted(), forKey: Self.defaultsKey)
        ledger.noteKeepOn(key, on: keys.contains(key))
    }

    /// Takes the merged set from a sync: saved, but not recorded as the user's own change.
    func applySynced(_ merged: Set<String>) {
        guard merged != keys else { return }
        keys = merged
        defaults.set(keys.sorted(), forKey: Self.defaultsKey)
    }
}

/// Which Tuya room each Briturn group was assigned to, keyed by group id.
/// The stored room name is never pruned: if the room is missing for a while
/// (renamed, signed out, failed refresh) the group simply shows on its own
/// and rejoins the room when it comes back.
@MainActor
final class RoomAssignments: ObservableObject {
    static let defaultsKey = "myhome.briturnRoomAssignments"

    @Published private(set) var byGroup: [String: String]
    private let defaults: UserDefaults
    private let ledger: SyncLedger

    init(defaults: UserDefaults = .standard, ledger: SyncLedger? = nil) {
        self.defaults = defaults
        self.ledger = ledger ?? SyncLedger(defaults: defaults)
        byGroup = defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
    }

    func room(for groupID: String) -> String? { byGroup[groupID] }

    /// Nil makes the group its own room again.
    func assign(groupID: String, room: String?) {
        if let room = room { byGroup[groupID] = room } else { byGroup.removeValue(forKey: groupID) }
        defaults.set(byGroup, forKey: Self.defaultsKey)
        ledger.noteAssignment(groupID: groupID, room: room)
    }

    /// Takes the merged assignments from a sync: saved, but not recorded as the user's own change.
    func applySynced(_ merged: [String: String]) {
        guard merged != byGroup else { return }
        byGroup = merged
        defaults.set(byGroup, forKey: Self.defaultsKey)
    }
}
