import Foundation

/// A change went to the light, was not stored as sent, and the light's earlier timers could not be put
/// back either. `saved` holds them.
public struct BriturnTimersNotRestored: Error, LocalizedError, Sendable {
    public let saved: [BriturnTimerRecord]
    public let cause: String
    /// `saved`, as a read of the light would have listed them.
    public var held: BriturnTimersResult { BriturnTimersResult(records: saved) }

    public init(saved: [BriturnTimerRecord], cause: String) {
        self.saved = saved
        self.cause = cause
    }

    public var errorDescription: String? {
        "the light's timers may have changed and could not be put back: \(cause)"
    }
}

/// Nothing was sent: the light no longer holds the timer as it was read.
public struct BriturnTimerOutdated: Error, LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { "this timer has changed on the light; reload and try again" }
}

/// Why a timer change failed, in one word for the apps.
public enum BriturnTimerFailure: String, Sendable {
    case outdated, lost, unconfirmed

    public init(_ error: Error) {
        switch error {
        case is BriturnTimerOutdated: self = .outdated
        case is BriturnTimersNotRestored: self = .lost
        default: self = .unconfirmed
        }
    }
}

/// Changes to a single slot of a light's own timer table; every other slot is left alone.
extension BriturnLANClient {
    /// The light's six slots as it holds them, once every change queued for it is done.
    public func timerRecords(ip: String) async throws -> [BriturnTimerRecord] {
        try await serially(ip: ip) { try await self.records(ip: ip) }
    }

    private func records(ip: String) async throws -> [BriturnTimerRecord] {
        guard try await holdsE0Timers(ip: ip) else {
            throw BriturnLANError("this light's timers cannot be changed one at a time")
        }
        guard let records = await readE0(ip: ip) else {
            throw BriturnLANError("light did not answer the schedule read; try Reload")
        }
        return records
    }

    /// Change the timer whose `handle` was read earlier; returns its new handle. Succeeds only when the light
    /// reads back with that one slot changed; otherwise the earlier table is put back and this throws,
    /// `BriturnTimersNotRestored` if that failed too.
    @discardableResult
    public func changeTimer(id: String, ip: String, handle: String, _ change: BriturnTimerChange) async throws -> String {
        guard let old = BriturnTimerRecord(handle: handle) else { throw BriturnLANError("unknown timer") }
        let new = try change.applied(to: old)
        try await serially(ip: ip) { try await self.replace(old, with: new, id: id, ip: ip) }
        return new.handle
    }

    /// Send all six saved slots, whatever they hold, and check the light then holds exactly them.
    public func restoreTimers(id: String, ip: String, _ saved: [BriturnTimerRecord]) async throws {
        try await serially(ip: ip) { try await self.restore(saved, id: id, ip: ip) }
    }

    private func replace(_ old: BriturnTimerRecord, with new: BriturnTimerRecord, id: String, ip: String) async throws {
        try await confirm(id: id, ip: ip)
        let before = try await records(ip: ip)
        guard let slot = before.firstIndex(of: old) else { throw BriturnTimerOutdated() }
        var wanted = before
        wanted[slot] = new
        do {
            try await send([new], expecting: wanted, ip: ip)
        } catch {
            try await putBack(before, id: id, ip: ip, after: error)
            throw error
        }
    }

    private func restore(_ saved: [BriturnTimerRecord], id: String, ip: String) async throws {
        guard saved.count == BriturnWire.timerCount else { throw BriturnLANError("a saved table has six timers") }
        try await confirm(id: id, ip: ip)
        try await send(saved, expecting: saved, ip: ip)
    }

    private func putBack(_ saved: [BriturnTimerRecord], id: String, ip: String, after cause: Error) async throws {
        for _ in 0..<max(config.scheduleReadAttempts, 1) {
            if (try? await restore(saved, id: id, ip: ip)) != nil { return }
            await pause(config.scheduleRetryGap)
        }
        throw BriturnTimersNotRestored(saved: saved, cause: cause.localizedDescription)
    }

    private func send(_ slots: [BriturnTimerRecord], expecting table: [BriturnTimerRecord], ip: String) async throws {
        guard await writeFrames(ip: ip, slots.map(\.frame)) else { throw BriturnLANError("timer write failed") }
        await pause(config.timerSettleDelay)
        guard try await records(ip: ip) == table else {
            throw BriturnLANError("the light did not store the timer as sent")
        }
    }

    /// Addresses move between lights, so the light itself must say it is the one meant.
    private func confirm(id: String, ip: String) async throws {
        guard await answers(id: id, ip: ip) else { throw BriturnLANError("the light did not answer at its address") }
    }
}
