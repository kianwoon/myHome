// Value types shared by every host that drives a KEF speaker (the Mac
// DeviceStore and the iOS speaker model): the last reading, a write's outcome
// and how fresh a reading is.
import Foundation

/// What the last control/readback attempt of one KEF control produced.
public struct KEFReading: Equatable {
    public var state = KEFState()
    /// Independent of the latest error: the last time ANY read succeeded.
    public var lastSuccess: Date?
    public var lastError: KEFError?
    public var failures = 0
    public var nextAttempt: Date?
    public var lastAttempt: Date?
    /// Bumped by every write; a read that started before a newer write is dropped.
    public private(set) var generation = 0
    /// The newest write under way per control, by its generation.
    private var writes: [KEFPendingControl: Int] = [:]
    public var pending: Set<KEFPendingControl> { Set(writes.keys) }
    public init() {}

    /// Starts a write and returns its generation.
    public mutating func begin(_ control: KEFPendingControl) -> Int {
        generation += 1
        writes[control] = generation
        return generation
    }

    /// An older write that ends leaves the newer one of the same control pending.
    public mutating func end(_ control: KEFPendingControl, generation: Int) {
        if writes[control] == generation { writes[control] = nil }
    }
}

public enum KEFWriteOutcome: Equatable {
    /// A readback shows the commanded value.
    case confirmed(KEFState)
    /// The speaker answered but still shows something else.
    case mismatch(KEFState)
    /// Accepted by HTTP, readback unavailable.
    case unconfirmed(String)
    /// A newer intent replaced this one before it was sent, or overtook it before its readback.
    case superseded
    case failed(KEFError)
}

public enum KEFFreshness: Equatable { case fresh, stale, never }
