import Foundation

/// How one path's write ended, as the write path reports it. The apps map their own errors in:
/// a confirmed set, a write that went out with no confirmation (for Bluetooth,
/// `TuyaBLEError.notConfirmed`), or a failure before anything reached the device.
public enum PathWriteResult: Sendable, Equatable {
    case confirmed
    case writtenNotConfirmed
    case failed
}

/// What one path reported for a tap.
public struct PathAttempt: Sendable, Equatable {
    public let path: ReachPath
    public let result: PathWriteResult

    public init(path: ReachPath, result: PathWriteResult) {
        self.path = path
        self.result = result
    }
}

/// The three ways a tap can end (R4a).
public enum TapOutcome: Sendable, Equatable {
    /// The device confirmed the new value.
    case done
    /// The write went out over `via` but no confirmation came back. The value stays unknown.
    case sentNotConfirmed(via: ReachPath)
    /// Nothing reached the device; these paths were tried, in order.
    case didNotRespond(tried: [ReachPath])

    /// Decides the outcome from what each path reported, in the order they were tried:
    /// any confirmation wins; else the first unconfirmed write; else nothing responded.
    public static func decide(_ attempts: [PathAttempt]) -> TapOutcome {
        if attempts.contains(where: { $0.result == .confirmed }) { return .done }
        if let sent = attempts.first(where: { $0.result == .writtenNotConfirmed }) {
            return .sentNotConfirmed(via: sent.path)
        }
        var tried: [ReachPath] = []
        for attempt in attempts where !tried.contains(attempt.path) { tried.append(attempt.path) }
        return .didNotRespond(tried: tried)
    }
}
