import Foundation
import TuyaCloud
import TuyaLocal
import XCTest
@testable import NativeBackend

typealias DPS = [String: TuyaLocalValue]

/// A settable monotonic clock.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval = 1000

    var now: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        current += seconds
        lock.unlock()
    }

    var reader: @Sendable () -> TimeInterval { { [self] in now } }
}

/// Scripted replacement for every TuyaLocalDevice: per-address queues of
/// results (the last one repeats), a call log, and in-flight gauges. No socket
/// is ever opened.
final class FakeWire: @unchecked Sendable {
    enum Op: Equatable { case status, set }
    struct Call: Equatable {
        let ip: String
        let id: String
        let op: Op
    }

    private let lock = NSLock()
    private var statusScripts: [String: [Result<DPS, TuyaLocalError>]] = [:]
    private var setScripts: [String: [Result<DPS?, TuyaLocalError>]] = [:]
    private(set) var calls: [Call] = []
    private var inFlight: [String: Int] = [:]
    private var totalInFlight = 0
    private(set) var maxPerDevice = 0
    private(set) var maxTotal = 0
    var holdSeconds: Double = 0

    func script(status ip: String, _ results: [Result<DPS, TuyaLocalError>]) {
        lock.lock(); statusScripts[ip] = results; lock.unlock()
    }

    func script(set ip: String, _ results: [Result<DPS?, TuyaLocalError>]) {
        lock.lock(); setScripts[ip] = results; lock.unlock()
    }

    func callsSnapshot() -> [Call] {
        lock.lock(); defer { lock.unlock() }
        return calls
    }

    var factory: LocalDeviceFactory {
        { [self] target in FakeDevice(wire: self, target: target) }
    }

    /// Pops the next scripted result for an address; the last one repeats.
    private static func next<T>(_ ip: String, queue: inout [String: [Result<T, TuyaLocalError>]],
                                fallback: Result<T, TuyaLocalError>) -> Result<T, TuyaLocalError> {
        guard var results = queue[ip], !results.isEmpty else { return fallback }
        let head = results[0]
        if results.count > 1 { results.removeFirst() }
        queue[ip] = results
        return head
    }

    fileprivate func perform(_ target: LocalTarget, _ op: Op) async -> Result<DPS?, TuyaLocalError> {
        let (outcome, hold) = begin(target, op)
        if hold > 0 { try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000)) }
        end(target)
        return outcome
    }

    private func begin(_ target: LocalTarget, _ op: Op) -> (Result<DPS?, TuyaLocalError>, Double) {
        lock.lock()
        defer { lock.unlock() }
        calls.append(Call(ip: target.ip, id: target.id, op: op))
        inFlight[target.id, default: 0] += 1
        totalInFlight += 1
        maxPerDevice = max(maxPerDevice, inFlight[target.id] ?? 0)
        maxTotal = max(maxTotal, totalInFlight)
        let outcome: Result<DPS?, TuyaLocalError>
        switch op {
        case .status:
            let result = Self.next(target.ip, queue: &statusScripts, fallback: .success(["1": .bool(true)]))
            outcome = result.map { Optional($0) }
        case .set:
            outcome = Self.next(target.ip, queue: &setScripts, fallback: .success(["1": .bool(true)]))
        }
        return (outcome, holdSeconds)
    }

    private func end(_ target: LocalTarget) {
        lock.lock()
        defer { lock.unlock() }
        inFlight[target.id, default: 1] -= 1
        totalInFlight -= 1
    }
}

private struct FakeDevice: LocalDeviceTransport {
    let wire: FakeWire
    let target: LocalTarget

    func status() async throws -> DPS {
        switch await wire.perform(target, .status) {
        case .success(let dps): return dps ?? [:]
        case .failure(let error): throw error
        }
    }

    func set(dps: DPS) async throws -> DPS? {
        switch await wire.perform(target, .set) {
        case .success(let echo): return echo
        case .failure(let error): throw error
        }
    }
}

/// An ARP reader that returns a fixed table and counts reads.
final class FakeARP: ARPReading, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [ARPEntry]
    private(set) var reads = 0

    init(_ table: [ARPEntry]) { self.table = table }

    func setTable(_ new: [ARPEntry]) {
        lock.lock(); table = new; lock.unlock()
    }

    func readARP() async -> [ARPEntry] {
        lock.withLock {
            reads += 1
            return table
        }
    }
}

final class FakeSweeper: SubnetSweeping, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var targets: [String] = []

    func sweep(near ip: String) async -> Int {
        lock.withLock { targets.append(ip) }
        return 0
    }
}

func tuyaError(_ code: Int) -> TuyaLocalError {
    TuyaLocalError(code: code, message: Fixture.config().local.errorTexts[String(code)])
}
