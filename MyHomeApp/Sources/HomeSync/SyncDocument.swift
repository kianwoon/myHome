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

/// The whole sync file: the four user stores and nothing else (no tokens, no account data).
/// Favorites and Keep on are a bool per item key; assignments a room per group id (nil = back to its own
/// room); scenes the scene's JSON per scene UUID, carried as opaque bytes.
public struct SyncDocument: Codable, Equatable {
    /// The only layout this build reads or writes. A file with another version is left alone.
    public static let currentVersion = 1

    public var version: Int
    public var favorites: [String: SyncRecord<Bool>]
    public var keepOn: [String: SyncRecord<Bool>]
    public var assignments: [String: SyncRecord<String>]
    public var scenes: [String: SyncRecord<Data>]

    public init(favorites: [String: SyncRecord<Bool>] = [:], keepOn: [String: SyncRecord<Bool>] = [:],
                assignments: [String: SyncRecord<String>] = [:], scenes: [String: SyncRecord<Data>] = [:]) {
        version = Self.currentVersion
        self.favorites = favorites
        self.keepOn = keepOn
        self.assignments = assignments
        self.scenes = scenes
    }

    public static let empty = SyncDocument()

    public var liveFavorites: Set<String> { Set(favorites.filter { $0.value.value == true }.keys) }
    public var liveKeepOn: Set<String> { Set(keepOn.filter { $0.value.value == true }.keys) }
    public var liveAssignments: [String: String] { assignments.compactMapValues { $0.value } }
    public var liveScenes: [String: Data] { scenes.compactMapValues { $0.value } }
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
        guard header.version == SyncDocument.currentVersion else { throw Failure.unsupportedVersion(header.version) }
        guard let document = try? JSONDecoder().decode(SyncDocument.self, from: data) else { throw Failure.unreadable }
        return document
    }
}
