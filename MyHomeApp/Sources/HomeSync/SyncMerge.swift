import Foundation

/// What the engine found when it read the sync file.
public enum SyncRemote: Equatable {
    /// The folder is fine and the file is not there yet: an empty remote.
    case missing
    /// Anything that stops the file from being trusted (not downloaded, unreadable, unknown version).
    case unreadable
    case document(SyncDocument)

    /// Bytes from the file through the codec; a decode failure of any kind is `.unreadable`.
    public static func from(data: Data) -> SyncRemote {
        guard let document = try? SyncCodec.decode(data) else { return .unreadable }
        return .document(document)
    }
}

/// The decision for one sync round.
public enum SyncPlan: Equatable {
    /// Do not touch anything: keep the local stores, write nothing.
    case skip
    /// Apply `merged` to the local stores; write it to the file only when `writeNeeded`.
    case apply(merged: SyncDocument, writeNeeded: Bool)
}

public enum SyncMerge {
    /// The one decision the engine calls: a remote that cannot be trusted (the file or any unresolved
    /// conflict version) skips the round; a missing file is an empty remote. The merged document also
    /// folds in the conflict versions, so resolving them loses nothing.
    public static func plan(local: SyncDocument, remote: SyncRemote, conflicts: [SyncRemote] = []) -> SyncPlan {
        var remoteDocument = SyncDocument.empty
        switch remote {
        case .unreadable: return .skip
        case .missing: break
        case .document(let document): remoteDocument = document
        }
        var merged = merge(local, remoteDocument)
        for conflict in conflicts {
            switch conflict {
            case .unreadable: return .skip
            case .missing: continue
            case .document(let document): merged = merge(merged, document)
            }
        }
        return .apply(merged: merged, writeNeeded: merged != remoteDocument)
    }

    /// Per-key last-writer-wins: the later `modifiedAt` wins, a tie goes to the larger `deviceID`. A key
    /// on one side only is kept (so merging never deletes what the other side never heard of). Keep on
    /// fails safe: where the sides disagree and the timestamps tie, or either side is a fresh migration,
    /// the result is kept-on. Commutative and idempotent; the result carries no `fresh` marks.
    public static func merge(_ a: SyncDocument, _ b: SyncDocument) -> SyncDocument {
        SyncDocument(
            favorites: mergeRecords(a.favorites, b.favorites),
            keepOn: mergeKeepOn(a.keepOn, b.keepOn),
            assignments: mergeRecords(a.assignments, b.assignments),
            scenes: mergeRecords(a.scenes, b.scenes),
            aliases: mergeRecords(a.aliases, b.aliases))
    }

    private static func mergeRecords<V>(_ a: [String: SyncRecord<V>], _ b: [String: SyncRecord<V>]) -> [String: SyncRecord<V>] {
        var result: [String: SyncRecord<V>] = [:]
        for key in Set(a.keys).union(b.keys) {
            switch (a[key], b[key]) {
            case let (left?, right?): result[key] = winner(left, right)
            case let (only?, nil), let (nil, only?): result[key] = cleared(only)
            case (nil, nil): break
            }
        }
        return result
    }

    private static func mergeKeepOn(_ a: [String: SyncRecord<Bool>], _ b: [String: SyncRecord<Bool>]) -> [String: SyncRecord<Bool>] {
        var result: [String: SyncRecord<Bool>] = [:]
        for key in Set(a.keys).union(b.keys) {
            switch (a[key], b[key]) {
            case let (left?, right?): result[key] = keepOnWinner(left, right)
            case let (only?, nil), let (nil, only?): result[key] = cleared(only)
            case (nil, nil): break
            }
        }
        return result
    }

    private static func cleared<V>(_ record: SyncRecord<V>) -> SyncRecord<V> {
        var copy = record
        copy.fresh = false
        return copy
    }

    /// True when `a` is the later write; a full tie (same time and device) falls back to a stable order of
    /// the values, so both devices still pick the same one.
    private static func later<V>(_ a: SyncRecord<V>, than b: SyncRecord<V>) -> Bool {
        // A fresh migration record is data from before this device synced: its stamp is the time of
        // the merge, not of the edit, so it never beats a record the other side really wrote.
        if a.fresh != b.fresh { return b.fresh }
        if a.modifiedAt != b.modifiedAt { return a.modifiedAt > b.modifiedAt }
        if a.deviceID != b.deviceID { return a.deviceID > b.deviceID }
        return String(describing: a.value) > String(describing: b.value)
    }

    private static func winner<V>(_ a: SyncRecord<V>, _ b: SyncRecord<V>) -> SyncRecord<V> {
        cleared(later(a, than: b) ? a : b)
    }

    private static func keepOnWinner(_ a: SyncRecord<Bool>, _ b: SyncRecord<Bool>) -> SyncRecord<Bool> {
        let lww = winner(a, b)
        let disagree = (a.value == true) != (b.value == true)
        guard disagree, lww.value != true else { return lww }
        guard a.modifiedAt == b.modifiedAt || a.fresh || b.fresh else { return lww }
        // Fail safe: kept-on, as an ordinary record (latest time, larger device), so a later explicit off wins.
        return SyncRecord(value: true, modifiedAt: max(a.modifiedAt, b.modifiedAt), deviceID: max(a.deviceID, b.deviceID))
    }
}

/// What the four local stores hold right now.
public struct SyncLocalState: Equatable {
    public var favorites: Set<String>
    public var keepOn: Set<String>
    public var assignments: [String: String]
    /// Scene UUID string -> the scene's JSON.
    public var scenes: [String: Data]
    /// Light id -> the user's own name for it.
    public var aliases: [String: String]

    public init(favorites: Set<String> = [], keepOn: Set<String> = [], assignments: [String: String] = [:],
                scenes: [String: Data] = [:], aliases: [String: String] = [:]) {
        self.favorites = favorites
        self.keepOn = keepOn
        self.assignments = assignments
        self.scenes = scenes
        self.aliases = aliases
    }
}

public enum SyncMigration {
    /// The local document for a merge: the recorded changes (`ledger`), plus a `fresh` record stamped
    /// `stamp` for every item the stores hold that has no live record yet (data from before sync, or
    /// from before this device recorded changes). Items absent locally get nothing, never a tombstone,
    /// so an empty device merged with a full one yields the union.
    public static func localDocument(ledger: SyncDocument, state: SyncLocalState, stamp: Date, deviceID: String) -> SyncDocument {
        var document = ledger
        for key in state.favorites where document.favorites[key]?.value != true {
            document.favorites[key] = SyncRecord(value: true, modifiedAt: stamp, deviceID: deviceID, fresh: true)
        }
        for key in state.keepOn where document.keepOn[key]?.value != true {
            document.keepOn[key] = SyncRecord(value: true, modifiedAt: stamp, deviceID: deviceID, fresh: true)
        }
        for (group, room) in state.assignments where document.assignments[group]?.value != room {
            document.assignments[group] = SyncRecord(value: room, modifiedAt: stamp, deviceID: deviceID, fresh: true)
        }
        for (id, name) in state.aliases where document.aliases[id]?.value != name {
            document.aliases[id] = SyncRecord(value: name, modifiedAt: stamp, deviceID: deviceID, fresh: true)
        }
        for (id, json) in state.scenes where document.scenes[id]?.value == nil {
            // Not `stamp`: the first device to sync writes its records as ordinary ones, and a scene
            // nobody recorded an edit for would then beat another device's real, earlier edit.
            document.scenes[id] = SyncRecord(value: json, modifiedAt: .distantPast, deviceID: deviceID, fresh: true)
        }
        return document
    }
}
