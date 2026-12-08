import Foundation

/// Local-exchange health (local_health.py): a device that fails with a trigger
/// code (the bridge's 914, "Check device key or version", which wedged
/// firmware also produces) is routed cloud-first for a backoff window. When the
/// window ends the next call may try local once; a repeat failure doubles the
/// window (capped) and a local success clears the device.
///
/// Logs and state carry device ids and codes only, never keys. Thread-safe and
/// synchronous so any caller can ask `shouldSkipLocal` without awaiting.
public final class LocalHealth: @unchecked Sendable {
    private struct State {
        var failures: Int
        var until: TimeInterval
    }

    private let config: LocalHealthConfig
    private let clock: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var states: [String: State] = [:]

    /// `clock` is a monotonic seconds source; injectable for tests.
    public init(config: LocalHealthConfig, clock: @escaping @Sendable () -> TimeInterval) {
        self.config = config
        self.clock = clock
    }

    /// Seconds to skip local after `failures` consecutive trigger failures.
    func window(afterFailures failures: Int) -> TimeInterval {
        let doublings = Double(max(failures - 1, 0))
        return min(config.backoffSeconds * pow(2, doublings), config.maxBackoffSeconds)
    }

    /// Records a failed local exchange; only trigger codes arm the skip.
    public func noteFailure(id: String, code: Int?) {
        guard config.enabled, let code = code, config.codes.contains(String(code)) else { return }
        lock.lock()
        defer { lock.unlock() }
        var state = states[id] ?? State(failures: 0, until: 0)
        state.failures += 1
        state.until = clock() + window(afterFailures: state.failures)
        states[id] = state
    }

    /// A local exchange worked: forget the device's failures.
    public func noteSuccess(id: String) {
        lock.lock()
        defer { lock.unlock() }
        states[id] = nil
    }

    /// True while the device is inside its backoff window. Once it ends this
    /// returns false (one local attempt is allowed) but keeps the failure
    /// count, so a repeat failure doubles the window.
    public func shouldSkipLocal(id: String) -> Bool {
        guard config.enabled else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard let state = states[id] else { return false }
        return clock() < state.until
    }
}
