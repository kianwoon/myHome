import Foundation
import TuyaLocal

/// The bridge's local-exchange rules over `TuyaLocalDevice` (bridge.py
/// handle_status :521, _local_set / handle_set :576-628, with local_health and
/// lan_recovery): one serial lock per device for the whole exchange, a global
/// cap on exchanges in flight, v3.4 / 3.5 only, and the set and recovery rules.
///
/// This type owns the LOCAL half only. Falling back to the cloud, and
/// replying with the original local error when the cloud also fails, is the
/// dispatcher's job (milestone E); it asks `shouldSkipLocal` before calling.
public actor LocalExchange {
    private let config: NativeBackendConfig
    private let roster: DeviceRoster
    private let recovery: LANRecovery
    private let makeDevice: LocalDeviceFactory
    private let clock: @Sendable () -> TimeInterval
    private let gates: ExchangeGates
    /// Health is lock-based and synchronous, so it can be read without `await`.
    public nonisolated let health: LocalHealth

    public init(config: NativeBackendConfig, roster: DeviceRoster, recovery: LANRecovery, health: LocalHealth,
                makeDevice: @escaping LocalDeviceFactory, clock: @escaping @Sendable () -> TimeInterval) {
        self.config = config
        self.roster = roster
        self.recovery = recovery
        self.health = health
        self.makeDevice = makeDevice
        self.clock = clock
        self.gates = ExchangeGates(maxConcurrent: config.exchange.maxConcurrentExchanges)
    }

    /// A seconds clock that never goes backwards (for `started` and health).
    public static let monotonicClock: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// A factory that opens real sockets with the configured transport settings.
    public static func liveFactory(config: TuyaLocalConfig,
                                   environment: TuyaLocalEnvironment = .live) -> LocalDeviceFactory {
        { target in
            TuyaLocalDevice(id: target.id, ip: target.ip, localKey: target.key, version: target.version,
                            config: config, environment: environment)
        }
    }

    /// True while the device is inside its 914 backoff window (local_health).
    public nonisolated func shouldSkipLocal(_ id: String) -> Bool {
        health.shouldSkipLocal(id: id)
    }

    // MARK: - Status

    public func status(id: String) async -> LocalStatusResult {
        await gates.run(id: id) { await readStatus(id: id) }
    }

    /// Runs with the device lock held, so the roster is read after any queued
    /// exchange that moved the address has finished.
    private func readStatus(id: String) async -> LocalStatusResult {
        let entry: RosterEntry
        let target: LocalTarget
        switch lookup(id) {
        case .failure(let reason): return .noLocalPath(reason)
        case .success(let found): (entry, target) = found
        }
        let started = clock()
        do {
            let dps = try await makeDevice(target).status()
            health.noteSuccess(id: id)
            return .ok(dps)
        } catch {
            let failure = localError(error)
            health.noteFailure(id: id, code: failure.code)
            // The address may have moved (DHCP): re-locate by MAC and retry once
            // at the new address, else keep this error.
            guard let moved = await recovery.recover(entry, code: failure.code, started: started),
                  case .success(let retarget) = localTarget(for: moved) else { return .failed(failure) }
            do {
                let dps = try await makeDevice(retarget).status()
                health.noteSuccess(id: id)
                return .ok(dps)
            } catch {
                return .failed(localError(error))
            }
        }
    }

    // MARK: - Set

    public func set(id: String, dps: [String: TuyaLocalValue]) async -> LocalSetResult {
        await gates.run(id: id) { await write(dps, to: id) }
    }

    private func write(_ dps: [String: TuyaLocalValue], to id: String) async -> LocalSetResult {
        let entry: RosterEntry
        let target: LocalTarget
        switch lookup(id) {
        case .failure(let reason): return .noLocalPath(reason)
        case .success(let found): (entry, target) = found
        }
        let started = clock()
        do {
            let outcome = try await send(dps, through: makeDevice(target))
            health.noteSuccess(id: id)
            return .ok(outcome)
        } catch {
            let failure = localError(error)
            health.noteFailure(id: id, code: failure.code)
            // Never resend to the same address (a 901 can follow a write that
            // already went out): retry only when the MAC turned up elsewhere.
            guard let moved = await recovery.recover(entry, code: failure.code, started: started),
                  case .success(let retarget) = localTarget(for: moved), moved.ip != entry.ip else {
                return .failed(failure)
            }
            do {
                let outcome = try await send(dps, through: makeDevice(retarget))
                health.noteSuccess(id: id)
                return .ok(outcome)
            } catch {
                return .failed(localError(error))
            }
        }
    }

    /// One write. The device's echo is the confirmation; without one a single
    /// status readback is tried, and a failed readback is an UNKNOWN outcome,
    /// not a failed set (the command already reached the wire).
    private func send(_ dps: [String: TuyaLocalValue], through device: LocalDeviceTransport) async throws -> LocalSetOutcome {
        if let echo = try await device.set(dps: dps) {
            return LocalSetOutcome(dps: echo, confirmed: true)
        }
        do {
            return LocalSetOutcome(dps: try await device.status(), confirmed: true)
        } catch {
            return LocalSetOutcome(dps: nil, confirmed: false)
        }
    }

    // MARK: - Roster

    private func lookup(_ id: String) -> Result<(RosterEntry, LocalTarget), NoLocalPathReason> {
        guard let entry = (try? roster.entry(id: id)) ?? nil else { return .failure(.unknownDevice) }
        return localTarget(for: entry).map { (entry, $0) }
    }

    private func localTarget(for entry: RosterEntry) -> Result<LocalTarget, NoLocalPathReason> {
        guard let id = entry.id else { return .failure(.unknownDevice) }
        guard let ip = entry.ip else { return .failure(.noAddress) }
        guard let key = entry.key else { return .failure(.noKey) }
        guard let version = entry.localVersion else { return .failure(.unsupportedVersion(entry.versionText)) }
        return .success(LocalTarget(id: id, ip: ip, key: key, version: version))
    }

    /// Anything that is not already a numbered tinytuya error (a cancelled
    /// task, say) is reported as the timeout, the "outcome unknown" code.
    private func localError(_ error: Error) -> TuyaLocalError {
        if let known = error as? TuyaLocalError { return known }
        let code = TuyaLocalErrorCode.timeout
        return TuyaLocalError(code: code, message: config.local.errorTexts[String(code)])
    }
}
