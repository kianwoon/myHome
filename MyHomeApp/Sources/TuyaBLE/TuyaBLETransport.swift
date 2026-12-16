import Foundation
import os

// The seam between the session and a radio. The CoreBluetooth implementation is in
// TuyaBLECentral.swift; an ESPHome Bluetooth-proxy transport can be a second one.
// Nothing here references CoreBluetooth.

/// A live GATT connection to one device: the notify characteristic as a byte stream,
/// the write characteristic as `write`.
public protocol TuyaBLELink: AnyObject, Sendable {
    /// Notification fragments, in arrival order. Finishes when the link drops.
    var notifications: AsyncStream<[UInt8]> { get }
    /// Writes one fragment; returns when the radio accepted it.
    func write(_ fragment: [UInt8]) async throws
    func disconnect() async
}

public protocol TuyaBLETransport: Sendable {
    /// Adverts as they are heard (merged per peripheral). The stream ends when the
    /// consumer stops iterating. Empty when Bluetooth is unavailable.
    func adverts() -> AsyncStream<TuyaBLEAdvertReport>
    /// Connects, discovers the Tuya service and enables notifications, within `timeout` seconds.
    func connect(_ peripheralID: String, timeout: TimeInterval) async throws -> TuyaBLELink
    /// Like `connect(_:timeout:)`, for a device speaking `protocolVersion`: protocol 4 uses the
    /// FD50 characteristics when the device offers both, and the classic pair otherwise.
    func connect(_ peripheralID: String, timeout: TimeInterval, protocolVersion: UInt8) async throws -> TuyaBLELink
}

/// Whether the radio can be used, as far as a transport can tell.
public enum TuyaBLEAvailability: Equatable, Sendable {
    case unknown, ready, poweredOff, unauthorized, unsupported
}

/// Optional side of a transport that knows the radio's state (the CoreBluetooth one). Kept apart
/// so other transports and fakes need not implement it.
public protocol TuyaBLEAvailabilityReporting: Sendable {
    func availability() async -> TuyaBLEAvailability
}

extension TuyaBLETransport {
    /// Transports with a single GATT layout ignore the protocol version.
    public func connect(_ peripheralID: String, timeout: TimeInterval, protocolVersion: UInt8) async throws -> TuyaBLELink {
        try await connect(peripheralID, timeout: timeout)
    }
}

/// Every duration the package waits for comes from here; the caller supplies all of them.
public struct TuyaBLEConfig: Sendable {
    /// How long to listen for the device's advert when no peripheral id is given.
    public var findTimeout: TimeInterval
    public var connectTimeout: TimeInterval
    /// Wait for the reply to one request (DEVICE_INFO, PAIR, DEVICE_STATUS).
    public var responseTimeout: TimeInterval
    /// Wait for the device's own report confirming a `set`.
    public var confirmTimeout: TimeInterval
    public var ivSource: TuyaBLEIVSource
    public var now: @Sendable () -> Date
    public var timeZone: @Sendable () -> TimeZone

    public init(findTimeout: TimeInterval, connectTimeout: TimeInterval, responseTimeout: TimeInterval,
                confirmTimeout: TimeInterval, ivSource: @escaping TuyaBLEIVSource = TuyaBLEIV.random,
                now: @escaping @Sendable () -> Date = { Date() },
                timeZone: @escaping @Sendable () -> TimeZone = { TimeZone.current }) {
        self.findTimeout = findTimeout
        self.connectTimeout = connectTimeout
        self.responseTimeout = responseTimeout
        self.confirmTimeout = confirmTimeout
        self.ivSource = ivSource
        self.now = now
        self.timeZone = timeZone
    }
}

extension TuyaBLEConfig {
    /// Rejects durations that cannot be waited for (NaN, infinite, or too large for the clock).
    public func validate() throws {
        for seconds in [findTimeout, connectTimeout, responseTimeout, confirmTimeout] {
            _ = try TuyaBLETimeout.nanoseconds(seconds)
        }
    }
}

/// Seconds -> nanoseconds for `Task.sleep`, without the trap `UInt64(Double)` has on
/// NaN, infinity or overflow. Negative durations count as zero.
public enum TuyaBLETimeout {
    /// Largest whole number of seconds whose nanoseconds fit in a UInt64.
    public static var maxSeconds: TimeInterval { TimeInterval(UInt64.max / nanosecondsPerSecond) }
    private static let nanosecondsPerSecond: UInt64 = 1_000_000_000

    public static func nanoseconds(_ seconds: TimeInterval) throws -> UInt64 {
        guard seconds.isFinite, seconds <= maxSeconds else { throw TuyaBLEError.invalidValue("duration") }
        return UInt64(max(seconds, 0) * TimeInterval(nanosecondsPerSecond))
    }
}

/// The package's own logger: the host's bundle identifier as subsystem (process name
/// when it has none, e.g. tests), category `tuyable`. Never log keys or frame bytes.
enum TuyaBLELog {
    static let subsystem = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    static let ble = Logger(subsystem: subsystem, category: "tuyable")

    /// A short device tag for log lines (the uuid's last characters), so lines from two devices
    /// can be told apart. Not a secret: the uuid is broadcast in the device's adverts.
    static func tag(_ uuid: String) -> String { "[" + String(uuid.suffix(4)) + "]" }
}

/// A single-assignment future that may be completed before or after it is awaited,
/// and never resumes its awaiter twice (a timeout and a response can race safely).
final class TuyaBLEOneShot<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, Error>?
    private var continuation: CheckedContinuation<Value, Error>?

    /// Returns false when the future was already completed (this outcome was dropped).
    @discardableResult
    func fulfil(_ outcome: Result<Value, Error>) -> Bool {
        lock.lock()
        guard result == nil else { lock.unlock(); return false }
        result = outcome
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: outcome)
        return true
    }

    /// One awaiter only.
    func value() async throws -> Value {
        try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<Value, Error>) in
            lock.lock()
            if let done = result {
                lock.unlock()
                waiting.resume(with: done)
            } else {
                continuation = waiting
                lock.unlock()
            }
        }
    }

    /// Awaits the value, failing with `.timeout(stage)` after `seconds`.
    /// Throws `invalidValue` for a non-finite or unrepresentable duration.
    func value(timeout seconds: TimeInterval, stage: String) async throws -> Value {
        let nanoseconds = try TuyaBLETimeout.nanoseconds(seconds)
        let timer = Task { [self] in
            try await Task.sleep(nanoseconds: nanoseconds)
            fulfil(.failure(TuyaBLEError.timeout(stage)))
        }
        defer { timer.cancel() }
        return try await value()
    }
}
