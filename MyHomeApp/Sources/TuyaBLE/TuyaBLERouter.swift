import Foundation

// The shared "Bluetooth first" router both apps use. It owns one transport, listens to
// adverts to know which devices are in range, and runs `set` against a device one at a
// time, keeping the link for a configured idle time so a burst of commands pays for one
// connect. It knows nothing about the apps: callers pass credentials and DPs in.

/// Every duration the router needs. The host supplies all of them (no defaults here);
/// `Codable` so an app can read it straight from its configuration file.
public struct TuyaBLERouterConfig: Sendable, Codable, Equatable {
    /// A device counts as nearby this long after its last advert.
    public var heardWindowSeconds: Double
    /// Connecting to the peripheral (GATT, service, notifications).
    public var connectTimeoutSeconds: Double
    /// Waiting for the reply to one request (login, pair, a write).
    public var responseTimeoutSeconds: Double
    /// Waiting for the device's own report confirming a set.
    public var confirmTimeoutSeconds: Double
    /// Whole budget of one `set` (queueing, connect, login, write, confirm), so the caller's
    /// fallback still has time to run. Must leave room for the caller's own deadline.
    public var attemptTimeoutSeconds: Double
    /// How long the link stays up after the last command before it is closed (0 = at once).
    public var idleSeconds: Double
    /// How long closing a link waits for the radio before the transport drops it itself.
    public var disconnectTimeoutSeconds: Double
    /// How long a status read listens for the device's reports after asking for them; nil = the
    /// host never reads status over Bluetooth (`status` then throws).
    public var statusWindowSeconds: Double?

    public init(heardWindowSeconds: Double, connectTimeoutSeconds: Double, responseTimeoutSeconds: Double,
                confirmTimeoutSeconds: Double, attemptTimeoutSeconds: Double, idleSeconds: Double,
                disconnectTimeoutSeconds: Double, statusWindowSeconds: Double? = nil) {
        self.statusWindowSeconds = statusWindowSeconds
        self.heardWindowSeconds = heardWindowSeconds
        self.connectTimeoutSeconds = connectTimeoutSeconds
        self.responseTimeoutSeconds = responseTimeoutSeconds
        self.confirmTimeoutSeconds = confirmTimeoutSeconds
        self.attemptTimeoutSeconds = attemptTimeoutSeconds
        self.idleSeconds = idleSeconds
        self.disconnectTimeoutSeconds = disconnectTimeoutSeconds
    }

    /// Throws `invalidValue(<key>)` for a duration that cannot be waited for.
    public func validate() throws {
        let positive: [(String, Double)] = [
            ("heardWindowSeconds", heardWindowSeconds), ("connectTimeoutSeconds", connectTimeoutSeconds),
            ("responseTimeoutSeconds", responseTimeoutSeconds), ("confirmTimeoutSeconds", confirmTimeoutSeconds),
            ("attemptTimeoutSeconds", attemptTimeoutSeconds), ("disconnectTimeoutSeconds", disconnectTimeoutSeconds)]
        for (key, seconds) in positive where !(seconds > 0) || (try? TuyaBLETimeout.nanoseconds(seconds)) == nil {
            throw TuyaBLEError.invalidValue(key)
        }
        guard idleSeconds >= 0, (try? TuyaBLETimeout.nanoseconds(idleSeconds)) != nil else {
            throw TuyaBLEError.invalidValue("idleSeconds")
        }
        if let window = statusWindowSeconds, !(window > 0) || (try? TuyaBLETimeout.nanoseconds(window)) == nil {
            throw TuyaBLEError.invalidValue("statusWindowSeconds")
        }
    }

    /// The session's own timeouts. `findTimeout` is unused: the router always connects to the
    /// peripheral it heard.
    func sessionConfig(ivSource: @escaping TuyaBLEIVSource) -> TuyaBLEConfig {
        TuyaBLEConfig(findTimeout: heardWindowSeconds, connectTimeout: connectTimeoutSeconds,
                      responseTimeout: responseTimeoutSeconds, confirmTimeout: confirmTimeoutSeconds,
                      ivSource: ivSource)
    }
}

/// What a caller of `TuyaBLESession.set` can observe about the write: `claim` is asked just before
/// any frame is sent (false = do not send), `written` is told once all frames have gone out.
public struct TuyaBLEWriteHooks: Sendable {
    public let claim: @Sendable () -> Bool
    public let written: @Sendable () -> Void

    public init(claim: @escaping @Sendable () -> Bool, written: @escaping @Sendable () -> Void) {
        self.claim = claim
        self.written = written
    }
}

public actor TuyaBLERouter {
    /// One device's serialization state and (while idle) its open session.
    private final class Slot {
        var busy = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        var session: TuyaBLESession?
        var idleTask: Task<Void, Never>?
        /// Bumped by every command and by `stop`, so a stale idle close recognises itself.
        var generation = 0
    }

    private struct Heard {
        var peripheralID: String
        var protocolVersion: UInt8
        /// Last advert, or the last time a command was answered (the device is then nearby even
        /// if it stopped advertising). Drives route choice with `heardWindowSeconds`.
        var at: Date
        /// Last advert only: what `lastHeard` reports.
        var advertAt: Date
    }

    private let transport: TuyaBLETransport
    private let config: TuyaBLERouterConfig
    private let sessionConfig: TuyaBLEConfig
    private let now: @Sendable () -> Date
    private var heard: [String: Heard] = [:]
    private var slots: [String: Slot] = [:]
    private var scanTask: Task<Void, Never>?
    private var running = false
    /// Open Wi-Fi sheets: while above zero, background status reads of every device are refused
    /// so a scan or a send never waits behind one (a phone holds few links at a time).
    private var statusPauses = 0

    /// Pauses (true) or resumes (false) background status reads; calls nest. Logged, so a log
    /// collect shows when the Connect to Wi-Fi sheet was open.
    public func pauseStatusReads(_ paused: Bool) {
        statusPauses = max(0, statusPauses + (paused ? 1 : -1))
        TuyaBLELog.ble.notice("status reads \(self.statusPauses > 0 ? "paused" : "resumed", privacy: .public) (wifi sheet \(paused ? "open" : "closed", privacy: .public))")
    }
    /// Bumped by `stop`: a connect that finishes after a stop closes its own link.
    private var epoch = 0

    public init(transport: TuyaBLETransport, config: TuyaBLERouterConfig,
                now: @escaping @Sendable () -> Date = { Date() },
                ivSource: @escaping TuyaBLEIVSource = TuyaBLEIV.random) {
        self.transport = transport
        self.config = config
        self.sessionConfig = config.sessionConfig(ivSource: ivSource)
        self.now = now
    }

    // MARK: - Scanning

    /// Starts listening for adverts (the first call on the CoreBluetooth transport raises the
    /// system's Bluetooth prompt). Idempotent. If the advert stream ends by itself (Bluetooth
    /// unavailable) nothing is retried: devices simply never count as nearby.
    public func start() {
        guard !running else { return }
        running = true
        let adverts = transport.adverts()
        scanTask = Task { [weak self] in
            for await report in adverts {
                let uuid: String
                let version: UInt8
                switch TuyaBLEAdvertDecoder.decode(report.advertisement) {
                case .supported(let info): (uuid, version) = (info.deviceUUID, info.protocolVersion)
                case .protocol4(let info): (uuid, version) = (info.deviceUUID, TuyaBLEWire.protocolVersion4)
                default: continue
                }
                guard let self else { return }
                await self.record(uuid, peripheralID: report.peripheralID, protocolVersion: version)
            }
        }
    }

    /// Stops scanning, forgets what was heard and closes every link. Commands queued or in
    /// flight fail; none reconnects afterwards.
    public func stop() async {
        running = false
        epoch += 1
        scanTask?.cancel()
        scanTask = nil
        heard = [:]
        var open: [TuyaBLESession] = []
        for slot in slots.values {
            slot.idleTask?.cancel()
            slot.idleTask = nil
            slot.generation += 1
            if let session = slot.session { open.append(session) }
            slot.session = nil
        }
        for session in open { await session.disconnect() }
    }

    private func record(_ uuid: String, peripheralID: String, protocolVersion: UInt8) {
        guard running else { return }
        let seen = now()
        heard[uuid] = Heard(peripheralID: peripheralID, protocolVersion: protocolVersion, at: seen, advertAt: seen)
    }

    /// When the last advert from the device was heard; nil when none was heard (or the router is
    /// stopped). Like `advertisedProtocol` it ignores the heard window, so a caller can apply its own
    /// longer hold. Only adverts count: an answered command and an open link do not move it.
    public func lastHeard(uuid: String) -> Date? {
        guard running else { return nil }
        return heard[uuid]?.advertAt
    }

    /// The Bluetooth protocol (3 or 4) in the last advert heard from the device; nil when none
    /// was heard (or the router is stopped). Unlike `isNearby` it ignores the heard window.
    public func advertisedProtocol(uuid: String) -> UInt8? {
        guard running else { return nil }
        return heard[uuid]?.protocolVersion
    }

    /// True while the device was heard within the window, or this router holds a link to it.
    /// A connected peripheral usually stops advertising, so an open link counts.
    public func isNearby(uuid: String) -> Bool {
        guard running else { return false }
        if slots[uuid]?.session != nil { return true }
        guard let seen = heard[uuid] else { return false }
        return now().timeIntervalSince(seen.at) <= config.heardWindowSeconds
    }

    /// Every device uuid `isNearby` holds true for right now (empty while stopped).
    public func nearbyUUIDs() -> Set<String> {
        guard running else { return [] }
        let linked = slots.compactMap { $0.value.session != nil ? $0.key : nil }
        return Set(heard.keys.filter { isNearby(uuid: $0) }).union(linked)
    }

    // MARK: - Commands

    /// Writes `dps` and returns once the device itself reported them. Fails (never hangs past
    /// `attemptTimeoutSeconds`) so the caller can use its next path. Serialized per device:
    /// a second call waits for the first, and reuses its link if still open. A call that gave
    /// up (timed out) never writes afterwards: the caller has moved on to its fallback.
    /// When the write frames were all sent but the device never confirmed (its report did not come in
    /// time, or the attempt budget ran out after the write), it throws
    /// `TuyaBLEError.notConfirmed` instead of a timeout: the change may have happened.
    public func set(credentials: TuyaBLECredentials, dps: [TuyaBLEDataPoint]) async throws -> [TuyaBLEDataPoint] {
        try await attempt(credentials, op: "set") { session, attempt in
            try await session.set(dps, hooks: TuyaBLEWriteHooks(claim: { attempt.claimWrite() },
                                                                written: { attempt.markWritten() }))
        }
    }

    /// Asks the device for its data points and returns what it reported within
    /// `statusWindowSeconds` (same per-device serialization and attempt budget as `set`, plus
    /// that window). Throws `invalidValue("statusWindowSeconds")` when the host configured none.
    public func status(credentials: TuyaBLECredentials) async throws -> [TuyaBLEDataPoint] {
        guard let window = config.statusWindowSeconds else { throw TuyaBLEError.invalidValue("statusWindowSeconds") }
        guard statusPauses == 0 else { throw TuyaBLEError.busy }
        return try await attempt(credentials, op: "status", extraBudgetSeconds: window) { session, _ in
            try await session.status(window: window)
        }
    }

    /// Sends the Wi-Fi network to a bound device (see `TuyaBLESession.sendWifi`; the same per-device
    /// serialization and `attemptTimeoutSeconds` budget as `set`). The device's status byte (0 =
    /// done), or nil when it did not answer. `securityConfig` is asked for the cloud's config when
    /// the device takes the PSK variant; nothing is sent if the attempt was given up meanwhile. The
    /// link is held for at least `holdLinkSeconds` afterwards, so the device's progress
    /// notifications are received while it joins.
    public func sendWifi(credentials: TuyaBLECredentials, wifi: TuyaBLEWifiRequest, holdLinkSeconds: Double,
                         securityConfig: @escaping TuyaBLEWifiRegProvider) async throws -> UInt8? {
        try await attempt(credentials, op: "wifi send", holdSeconds: holdLinkSeconds) { session, attempt in
            try await session.sendWifi(wifi) { level in
                let reg = try await securityConfig(level)
                guard !attempt.abandoned else { throw TuyaBLEError.timeout("bluetooth attempt") }
                return reg
            }
        }
    }

    /// The Wi-Fi join progress the device reported on its current link since the last `sendWifi`
    /// (oldest first); empty when there is no link. Read while the link is held for the join.
    public func wifiProgress(uuid: String) async -> [TuyaBLEWifiProgress] {
        await slots[uuid]?.session?.wifiProgress ?? []
    }

    /// Protocol 3 join results (command 34) the held link has seen since the last send.
    public func wifiJoinResults(uuid: String) async -> [UInt8] {
        await slots[uuid]?.session?.wifiJoinResults ?? []
    }

    /// Has a bound device scan for nearby Wi-Fi networks (see `TuyaBLESession.scanWifi`; the same
    /// per-device serialization as `set`). The attempt budget is `attemptTimeoutSeconds` for the
    /// connect plus `timeoutSeconds` for the scan itself.
    public func scanWifi(credentials: TuyaBLECredentials, count: Int,
                         timeoutSeconds: Double) async throws -> [TuyaBLEWifiNetwork] {
        try await attempt(credentials, op: "wifi scan", extraBudgetSeconds: timeoutSeconds) { session, _ in
            try await session.scanWifi(count: count, timeoutSeconds: timeoutSeconds)
        }
    }

    /// Set when the caller stopped waiting for this attempt; read from the attempt's own task.
    private final class Attempt: @unchecked Sendable {
        private let lock = NSLock()
        private var gaveUp = false
        private var wroteFrames = false
        var abandoned: Bool {
            get { lock.lock(); defer { lock.unlock() }; return gaveUp }
            set { lock.lock(); gaveUp = newValue; lock.unlock() }
        }

        /// The one gate in front of a write: false once the caller gave up, so an abandoned attempt
        /// never writes. Taken under the same lock as `giveUp`, so the two cannot interleave.
        func claimWrite() -> Bool {
            lock.lock(); defer { lock.unlock() }
            return !gaveUp
        }

        /// Every write frame has gone out.
        func markWritten() { lock.lock(); wroteFrames = true; lock.unlock() }

        /// The caller stops waiting. True when the write had already gone out (so the outcome is
        /// "sent, not confirmed" rather than "never reached").
        func giveUp() -> Bool {
            lock.lock(); defer { lock.unlock() }
            gaveUp = true
            return wroteFrames
        }
    }

    /// Runs `operation` on the device's session within `attemptTimeoutSeconds` (plus
    /// `extraBudgetSeconds` for an operation that waits on purpose), serialized per device.
    private func attempt<T: Sendable>(_ credentials: TuyaBLECredentials, op: String, holdSeconds: Double? = nil,
                                      extraBudgetSeconds: Double = 0,
                                      _ operation: @escaping @Sendable (TuyaBLESession, Attempt) async throws -> T) async throws -> T {
        guard running else { throw TuyaBLEError.bluetoothUnavailable }
        let tag = TuyaBLELog.tag(credentials.uuid)
        TuyaBLELog.ble.notice("\(tag, privacy: .public) \(op, privacy: .public): start")
        let outcome = TuyaBLEOneShot<T>()
        let attempt = Attempt()
        Task {
            do {
                outcome.fulfil(.success(try await perform(credentials, attempt, holdSeconds: holdSeconds, operation)))
            } catch { outcome.fulfil(.failure(error)) }
        }
        do {
            let result = try await outcome.value(timeout: config.attemptTimeoutSeconds + extraBudgetSeconds, stage: "bluetooth attempt")
            TuyaBLELog.ble.notice("\(tag, privacy: .public) \(op, privacy: .public): done")
            return result
        } catch {
            let wrote = attempt.giveUp()
            // Notice level, so a log collect shows which step ran out of time. Errors carry stage
            // names and codes, never keys.
            TuyaBLELog.ble.notice("\(tag, privacy: .public) \(op, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            // The budget ran out after the write went out: the caller must not read it as "never reached".
            if wrote, op == "set", case TuyaBLEError.timeout("bluetooth attempt") = error { throw TuyaBLEError.notConfirmed }
            throw error
        }
    }

    private func perform<T: Sendable>(_ credentials: TuyaBLECredentials, _ attempt: Attempt, holdSeconds: Double?,
                                      _ operation: (TuyaBLESession, Attempt) async throws -> T) async throws -> T {
        let uuid = credentials.uuid
        let slot = slot(for: uuid)
        await lock(slot)
        defer { unlock(slot) }
        guard running else { throw TuyaBLEError.bluetoothUnavailable }
        guard !attempt.abandoned else { throw TuyaBLEError.timeout("bluetooth attempt") }
        slot.idleTask?.cancel()
        slot.idleTask = nil
        slot.generation += 1
        let session = try await openSession(slot, credentials)
        guard !attempt.abandoned else {
            // Connected too late: keep the link for the next command, but do not write.
            scheduleIdleClose(slot, uuid: uuid)
            throw TuyaBLEError.timeout("bluetooth attempt")
        }
        do {
            let result = try await operation(session, attempt)
            // The device just answered: it is nearby even if it stopped advertising.
            heard[uuid]?.at = now()
            if holdSeconds == 0 {
                // Released at once: a protocol 3 Wi-Fi combo fan seen 2026-12-16 joined Wi-Fi only
                // after the phone let go of it.
                await close(slot)
            } else {
                scheduleIdleClose(slot, uuid: uuid, holdSeconds: holdSeconds)
            }
            return result
        } catch {
            await close(slot)
            throw error
        }
    }

    private func openSession(_ slot: Slot, _ credentials: TuyaBLECredentials) async throws -> TuyaBLESession {
        if let session = slot.session {
            if await session.isOpen { return session }
            await close(slot)
        }
        guard let seen = heard[credentials.uuid], now().timeIntervalSince(seen.at) <= config.heardWindowSeconds else {
            throw TuyaBLEError.deviceNotFound
        }
        let startedIn = epoch
        let session = try await TuyaBLESession.connect(credentials: credentials, transport: transport,
                                                       config: sessionConfig, peripheralID: seen.peripheralID,
                                                       protocolVersion: seen.protocolVersion)
        guard running, epoch == startedIn else {
            await session.disconnect()
            throw TuyaBLEError.bluetoothUnavailable
        }
        slot.session = session
        return session
    }

    private func close(_ slot: Slot) async {
        let session = slot.session
        slot.session = nil
        await session?.disconnect()
    }

    // MARK: - Idle close

    /// Closes the link after `idleSeconds` unless another command arrives first. The close runs
    /// under the device's lock, so a command that comes during it waits for the disconnect and
    /// then connects fresh (never `busy`).
    private func scheduleIdleClose(_ slot: Slot, uuid: String, holdSeconds: Double? = nil) {
        let generation = slot.generation
        let seconds = max(config.idleSeconds, holdSeconds ?? 0)
        let nanoseconds = (try? TuyaBLETimeout.nanoseconds(seconds)) ?? 0
        slot.idleTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: nanoseconds) } catch { return }
            await self?.idleClose(uuid: uuid, generation: generation)
        }
    }

    private func idleClose(uuid: String, generation: Int) async {
        guard let slot = slots[uuid], slot.generation == generation else { return }
        await lock(slot)
        defer { unlock(slot) }
        guard slot.generation == generation, slot.session != nil else { return }
        slot.idleTask = nil
        await close(slot)
    }

    // MARK: - Per-device lock

    private func slot(for uuid: String) -> Slot {
        if let existing = slots[uuid] { return existing }
        let created = Slot()
        slots[uuid] = created
        return created
    }

    /// FIFO: the lock is handed straight to the next waiter, never released in between.
    private func lock(_ slot: Slot) async {
        guard slot.busy else { slot.busy = true; return }
        await withCheckedContinuation { slot.waiters.append($0) }
    }

    private func unlock(_ slot: Slot) {
        if slot.waiters.isEmpty { slot.busy = false } else { slot.waiters.removeFirst().resume() }
    }
}

#if canImport(CoreBluetooth)
extension TuyaBLERouter {
    /// A router over the CoreBluetooth transport. No central is created until `start()`,
    /// and none at all under XCTest.
    public static func live(config: TuyaBLERouterConfig) -> TuyaBLERouter {
        TuyaBLERouter(transport: TuyaBLECentralTransport(disconnectTimeout: config.disconnectTimeoutSeconds,
                                                         allowDuplicateAdverts: true),
                      config: config)
    }
}
#endif
