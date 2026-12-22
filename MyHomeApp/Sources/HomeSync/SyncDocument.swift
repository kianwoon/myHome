import Foundation

/// One synced value: the value (nil = deleted, a tombstone), when it was last changed and by which
/// device. `deviceID` only breaks a timestamp tie, so two devices always pick the same winner.
public struct SyncRecord<Value: Codable & Equatable>: Codable, Equatable {
    public var value: Value?
    public var modifiedAt: Date
    public var deviceID: String
    /// True only for a record a device stamped itself while migrating existing local data on its
    /// first sync. Local, in memory: never written to the file, and cleared by every merge, so it
    /// cannot outlive the first sync (otherwise Keep on could never be switched off afterwards).
    public var fresh: Bool

    public init(value: Value?, modifiedAt: Date, deviceID: String, fresh: Bool = false) {
        self.value = value
        self.modifiedAt = modifiedAt
        self.deviceID = deviceID
        self.fresh = fresh
    }

    private enum Keys: String, CodingKey { case value, modifiedAt, deviceID }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        value = try c.decodeIfPresent(Value.self, forKey: .value)
        modifiedAt = try c.decode(Date.self, forKey: .modifiedAt)
        deviceID = try c.decode(String.self, forKey: .deviceID)
        fresh = false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encodeIfPresent(value, forKey: .value)
        try c.encode(modifiedAt, forKey: .modifiedAt)
        try c.encode(deviceID, forKey: .deviceID)
    }
}

/// The whole sync file: the five user stores and nothing else (no tokens, no account data).
/// Favorites and Keep on are a bool per item key; assignments a room per group id (nil = back to its own
/// room); scenes the scene's JSON per scene UUID, carried as opaque bytes; aliases a name per light id.
public struct SyncDocument: Codable, Equatable {
    /// The layout this build writes. 2: a scene may hold speaker steps and the Mac's phrases and times,
    /// which a build that only knows 1 would drop when it saves; such a build leaves a newer file alone.
    public static let currentVersion = 2
    /// The layouts this build reads. A file with another version is left alone.
    public static let readableVersions = 1...currentVersion

    public var version: Int
    public var favorites: [String: SyncRecord<Bool>]
    public var keepOn: [String: SyncRecord<Bool>]
    public var assignments: [String: SyncRecord<String>]
    public var scenes: [String: SyncRecord<Data>]
    /// The user's own light names per light id (nil = the rename was cleared). Added after the first
    /// layout, so it is optional on read: a file written before it decodes with none, and a build that
    /// does not know it ignores the key (same `version`).
    public var aliases: [String: SyncRecord<String>]

    public init(favorites: [String: SyncRecord<Bool>] = [:], keepOn: [String: SyncRecord<Bool>] = [:],
                assignments: [String: SyncRecord<String>] = [:], scenes: [String: SyncRecord<Data>] = [:],
                aliases: [String: SyncRecord<String>] = [:]) {
        version = Self.currentVersion
        self.favorites = favorites
        self.keepOn = keepOn
        self.assignments = assignments
        self.scenes = scenes
        self.aliases = aliases
    }

    private enum Keys: String, CodingKey { case version, favorites, keepOn, assignments, scenes, aliases }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        version = try c.decode(Int.self, forKey: .version)
        favorites = try c.decode([String: SyncRecord<Bool>].self, forKey: .favorites)
        keepOn = try c.decode([String: SyncRecord<Bool>].self, forKey: .keepOn)
        assignments = try c.decode([String: SyncRecord<String>].self, forKey: .assignments)
        scenes = try c.decode([String: SyncRecord<Data>].self, forKey: .scenes)
        aliases = try c.decodeIfPresent([String: SyncRecord<String>].self, forKey: .aliases) ?? [:]
    }

    public static let empty = SyncDocument()

    public var liveFavorites: Set<String> { Set(favorites.filter { $0.value.value == true }.keys) }
    public var liveKeepOn: Set<String> { Set(keepOn.filter { $0.value.value == true }.keys) }
    public var liveAssignments: [String: String] { assignments.compactMapValues { $0.value } }
    public var liveScenes: [String: Data] { scenes.compactMapValues { $0.value } }
    public var liveAliases: [String: String] { aliases.compactMapValues { $0.value } }
}

/// Bytes <-> document. Sorted keys and exact `Double` dates, so a document encodes to the same bytes
/// every time and a record's timestamp survives a round trip unchanged.
public enum SyncCodec {
    public enum Failure: Error, Equatable {
        case unreadable
        case unsupportedVersion(Int)
    }

    private struct Header: Decodable { let version: Int }

    public static func encode(_ document: SyncDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(document)
    }

    public static func decode(_ data: Data) throws -> SyncDocument {
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { throw Failure.unreadable }
        guard SyncDocument.readableVersions.contains(header.version) else { throw Failure.unsupportedVersion(header.version) }
        guard let document = try? JSONDecoder().decode(SyncDocument.self, from: data) else { throw Failure.unreadable }
        return document
    }
}
