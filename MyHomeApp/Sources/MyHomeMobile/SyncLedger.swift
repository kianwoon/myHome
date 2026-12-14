import Foundation
import HomeSync

extension Notification.Name {
    /// Posted whenever the user changes a synced store (not when a sync applies remote changes).
    static let syncLocalChange = Notification.Name("myhome.sync.localChange")
}

/// The sidecar that records WHEN each synced item last changed (and tombstones for deleted ones). The
/// stores stay the working copy in UserDefaults; every user edit also lands here, whether or not a sync
/// folder is chosen, so the first sync already knows what was deleted and when. One `SyncDocument` in
/// UserDefaults, read and written whole on each change (a few hundred small records at most).
@MainActor
final class SyncLedger {
    static let defaultsKey = "myhome.sync.ledger"
    static let deviceIDKey = "myhome.sync.deviceID"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Stable per install; breaks timestamp ties the same way on every device.
    var deviceID: String {
        if let id = defaults.string(forKey: Self.deviceIDKey) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: Self.deviceIDKey)
        return id
    }

    /// The recorded changes; unreadable data reads as empty (the stores are still the truth, and the
    /// next sync re-stamps what they hold as a migration).
    var document: SyncDocument {
        guard let data = defaults.data(forKey: Self.defaultsKey), let doc = try? SyncCodec.decode(data) else { return .empty }
        return doc
    }

    /// Stores what a sync produced, without announcing a local change.
    func replace(with document: SyncDocument) {
        if let data = try? SyncCodec.encode(document) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    func noteFavorite(_ key: String, on: Bool) { change { $0.favorites[key] = record(on) } }
    func noteKeepOn(_ key: String, on: Bool) { change { $0.keepOn[key] = record(on) } }
    func noteAssignment(groupID: String, room: String?) { change { $0.assignments[groupID] = record(room) } }
    /// A light rename; nil `name` = the rename was cleared (a tombstone).
    func noteAlias(lightID: String, name: String?) { change { $0.aliases[lightID] = record(name) } }
    func noteScene(id: UUID, json: Data?) { change { $0.scenes[id.uuidString] = record(json) } }

    private func record<V>(_ value: V?) -> SyncRecord<V> {
        SyncRecord(value: value, modifiedAt: Date(), deviceID: deviceID)
    }

    private func change(_ edit: (inout SyncDocument) -> Void) {
        var doc = document
        edit(&doc)
        replace(with: doc)
        NotificationCenter.default.post(name: .syncLocalChange, object: nil)
    }
}
