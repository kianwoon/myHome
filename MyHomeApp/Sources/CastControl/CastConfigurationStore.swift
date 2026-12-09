// Persistence for Cast speaker records (non-secret metadata only) plus the
// per-speaker reading value. Versioned JSON in UserDefaults.
import Foundation

public struct CastConfigurationStore {
    public static let storageKey = "cast.speakers.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> [CastSpeakerRecord] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let records = try? JSONDecoder().decode([CastSpeakerRecord].self, from: data) else { return [] }
        return records.filter { $0.version <= CastSpeakerRecord.currentVersion }
    }

    public func save(_ records: [CastSpeakerRecord]) {
        guard let data = try? JSONEncoder().encode(records.sorted { $0.id < $1.id }) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

public enum CastWriteOutcome: Equatable {
    case confirmed(CastState)
    case mismatch(CastState)
    case unconfirmed(String)
    case superseded
    case failed(CastError)
}

public enum CastFreshness: Equatable { case fresh, stale, never }

public struct CastReading: Equatable {
    public var state = CastState()
    public var lastSuccess: Date?
    public var lastError: CastError?
    public var failures = 0
    public var nextAttempt: Date?
    public var lastAttempt: Date?
    /// Bumped by every write; a read that started before a newer write is dropped.
    public var generation = 0
    public var pending: Set<CastPendingControl> = []
    public init() {}
}
