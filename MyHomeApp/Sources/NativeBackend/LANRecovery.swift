import Foundation

/// MAC-based address recovery (lan_recovery.py). A device's MAC is stable, its
/// IP is not. After a local connect fails (901 / 905) the kernel ARP table is
/// asked where the MAC lives now; the lookup sends nothing. A MAC the table
/// does not know schedules one background sweep (at most one per cooldown) so
/// the NEXT request can find it.
public actor LANRecovery {
    private let config: LANRecoveryConfig
    private let arp: ARPReading
    private let sweeper: SubnetSweeping
    private let roster: DeviceRoster
    private let clock: @Sendable () -> TimeInterval
    private var sweepRunning = false
    private var lastSweepStart: TimeInterval?
    private var sweepTask: Task<Void, Never>?

    public init(config: LANRecoveryConfig, arp: ARPReading, sweeper: SubnetSweeping, roster: DeviceRoster,
                clock: @escaping @Sendable () -> TimeInterval) {
        self.config = config
        self.arp = arp
        self.sweeper = sweeper
        self.roster = roster
        self.clock = clock
    }

    /// True when an error number means "the address did not answer".
    public func isConnectFailure(_ code: Int?) -> Bool {
        code.map { config.connectErrors.contains(String($0)) } ?? false
    }

    /// Re-locates a device after its address stopped answering.
    ///
    /// `started` is the clock time the failed attempt began. Returns the live
    /// roster record when a local retry should run, otherwise nil (keep the
    /// original error). A move is persisted even when the retry is skipped for
    /// exceeding the retry budget. Only an unreachable address triggers this,
    /// and a device with no MAC or id is never touched.
    public func recover(_ entry: RosterEntry, code: Int?, started: TimeInterval) async -> RosterEntry? {
        guard isConnectFailure(code), let mac = entry.mac, let id = entry.id else { return nil }
        let table = await arp.readARP()
        // A LAN host always has its gateway in the table: an empty read means
        // the table is unreadable, which a sweep cannot fix.
        guard !table.isEmpty else { return nil }
        switch ARPTable.resolve(mac: mac, currentIP: entry.ip, entries: table) {
        case .unchanged:
            return nil
        case .needsSweep:
            startSweep(near: entry.ip)
            return nil
        case .moved(let newIP):
            let moved: RosterEntry?
            do { moved = try roster.setIP(id: id, ip: newIP) } catch { return nil }
            guard let live = moved, live.ip == newIP, clock() - started <= config.retryBudgetSeconds else { return nil }
            return live
        }
    }

    /// Starts a background sweep unless one is running or ran within the
    /// cooldown. Returns whether one was started.
    @discardableResult
    public func startSweep(near ip: String?) -> Bool {
        guard let ip = ip, !ip.isEmpty, !sweepRunning else { return false }
        let now = clock()
        if let last = lastSweepStart, now - last < config.sweepCooldownSeconds { return false }
        sweepRunning = true
        lastSweepStart = now
        let sweeper = self.sweeper
        sweepTask = Task { [weak self] in
            _ = await sweeper.sweep(near: ip)
            await self?.sweepFinished()
        }
        return true
    }

    /// Completes when the current background sweep (if any) has finished.
    public func waitForSweep() async {
        await sweepTask?.value
    }

    private func sweepFinished() {
        sweepRunning = false
    }
}
