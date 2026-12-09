// Persistence for local KEF speaker records (non-secret metadata only),
// plus the per-speaker serial gate. Versioned JSON in UserDefaults.
import Foundation

public struct KEFConfigurationStore {
    public static let storageKey = "kef.speakers.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> [KEFSpeakerRecord] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let records = try? JSONDecoder().decode([KEFSpeakerRecord].self, from: data) else { return [] }
        // Unknown future versions are ignored rather than half-read.
        return records.filter { $0.version <= KEFSpeakerRecord.currentVersion }
    }

    public func save(_ records: [KEFSpeakerRecord]) {
        guard let data = try? JSONEncoder().encode(records.sorted { $0.id < $1.id }) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

public enum KEFPendingControl: String, Hashable, Sendable { case power, volume, mute, input }

/// One exchange at a time per speaker, FIFO (actors re-enter across awaits,
/// so a plain actor method would interleave).
public actor KEFSerialGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func run<T: Sendable>(_ work: @Sendable () async throws -> T) async rethrows -> T {
        if busy { await withCheckedContinuation { waiters.append($0) } }
        busy = true
        defer {
            if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
        }
        return try await work()
    }
}
