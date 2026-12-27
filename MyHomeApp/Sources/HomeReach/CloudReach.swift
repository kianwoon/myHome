/// How the last full cloud refreshes went, and what follows from that: a refresh that could not
/// reach the cloud is run again at the next poll, once, and the user is told only when that one
/// missed too. After that the regular full refresh takes over, so an outage is not hammered.
public struct CloudReach: Equatable, Sendable {
    /// Refreshes in a row that did not reach the cloud.
    private var misses = 0
    /// Why the latest one missed; nil once a refresh got through. A code or message, never a secret.
    public private(set) var lastMiss: String?

    public init() {}

    /// The cloud answered, whatever it said.
    public mutating func answered() { self = CloudReach() }

    public mutating func missed(_ reason: String) {
        misses += 1
        lastMiss = reason
    }

    /// The next poll should refresh again instead of waiting for the regular full refresh.
    public var retryDue: Bool { misses == 1 }

    /// The retry missed too, so the user should know.
    public var isOut: Bool { misses > 1 }
}
