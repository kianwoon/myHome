// A tap on a plain Tuya device: try every path this app has, report honestly what happened (R3, R4a),
// and the on-demand probe behind "Check again" (R7: with taps, the only Bluetooth reads).
import Foundation
import HomeReach
import NativeBackend

extension DeviceStore {
    // MARK: - Tap

    /// Sets the power of a plain Tuya device explicitly (a tap on Turn on / Turn off, a switch that is
    /// live, voice). It shows "Trying…" while in flight, bounded by `tapBudgetSeconds`, and ends in
    /// one of three outcomes: done (the device confirmed), sent but not confirmed (the value stays
    /// unknown), or nothing reached the device (it lists the paths tried).
    @discardableResult
    public func tuyaTap(_ device: Device, on: Bool) async -> TapOutcome {
        let id = device.id
        if tuyaReach.trying.contains(id) { return tuyaReach.outcomes[id] ?? .didNotRespond(tried: []) }
        tuyaReach.trying.insert(id)
        if tuyaReach.outcomes[id] != nil { tuyaReach.outcomes[id] = nil }
        recomputeTuyaReach()
        let started = tuyaReach.now()
        lastUserWriteAt[id] = started   // a poll that began before this tap can only carry the old value
        let budget = tuyaReach.config?.settings.tapBudgetSeconds
        let payload: [String: Any] = ["cmd": "set", "id": id, "dps": [Self.tuyaPowerDp: on]]
        var reply: [String: Any] = [:]
        var unanswered = false
        do {
            if let budget { reply = try await bridge.request(payload, timeout: budget) } else { reply = try await bridge.request(payload) }
        } catch {
            unanswered = true   // no answer at all: nothing is known to have been tried, and the write may have landed
        }
        var outcome = TapOutcome.decide(Self.pathAttempts(reply))
        if unanswered { noteTuyaUnconfirmedWrite(id) }
        switch outcome {
        case .done:
            let via = Self.pathAttempts(reply).first { $0.result == .confirmed }?.path ?? .lan
            if let raw = reply["dps"], let echoed = try? Self.decodeDps(raw) {
                lastSetReply[id] = (echoed, Date())
                applyStatus(id, decoded: echoed, viaCloud: Self.isRemoteVia(reply["via"]), recordsRead: false)
            }
            noteTuyaRead(id, power: on, via: via)
        case .sentNotConfirmed(let via):
            noteTuyaUnconfirmedWrite(id)
            if via != .bluetooth, let confirmed = await confirmByReadBack(id, on: on, since: started) { outcome = confirmed }
        case .didNotRespond:
            noteTuyaProbeFailed(id)
        }
        tuyaReach.trying.remove(id)
        if outcome != .done { tuyaReach.outcomes[id] = outcome }
        recomputeTuyaReach()
        return outcome
    }

    /// The paths a `set` reply says it tried, in order, as the shared model wants them.
    nonisolated static func pathAttempts(_ reply: [String: Any]) -> [PathAttempt] {
        guard let raw = reply[NativeBridge.setAttemptsKey] as? [[String: Any]] else {
            // A reply without `attempts` (an older or scripted bridge): an ok reply came over the path its
            // `via` tag names; the cloud's word is only "accepted", the others are confirmed unless said otherwise.
            guard reply["ok"] as? Bool == true else { return [] }
            let path = replyPath(reply["via"])
            let confirmed = path != .cloud && reply["confirmed"] as? Bool != false
            return [PathAttempt(path: path, result: confirmed ? .confirmed : .writtenNotConfirmed)]
        }
        return raw.compactMap { item in
            guard let path = (item[NativeBridge.attemptPathKey] as? String).flatMap(reachPath),
                  let result = (item[NativeBridge.attemptResultKey] as? String).flatMap(writeResult) else { return nil }
            return PathAttempt(path: path, result: result)
        }
    }

    private nonisolated static func reachPath(_ name: String) -> ReachPath? {
        switch name {
        case NativeBridge.pathLAN: return .lan
        case NativeBridge.pathCloud: return .cloud
        case NativeBridge.pathBluetooth: return .bluetooth
        default: return nil
        }
    }

    private nonisolated static func writeResult(_ name: String) -> PathWriteResult? {
        switch name {
        case NativeBridge.resultConfirmed: return .confirmed
        case NativeBridge.resultNotConfirmed: return .writtenNotConfirmed
        case NativeBridge.resultFailed: return .failed
        default: return nil
        }
    }

    /// Sends a `set`. A plain Tuya device gets the tap budget (Bluetooth, then LAN, then cloud need more than
    /// the bridge's default timeout); every other device keeps the default.
    func sendSet(_ device: Device, _ payload: [String: Any]) async throws -> [String: Any] {
        if isPlainTuya(device), let budget = tuyaReach.config?.settings.tapBudgetSeconds {
            return try await bridge.request(payload, timeout: budget)
        }
        return try await bridge.request(payload)
    }

    /// After a write the cloud accepted (or the LAN took without an echo), reads the device's status
    /// a few times, inside the tap budget, to see whether it took the value. Nil when it never showed.
    private func confirmByReadBack(_ id: String, on: Bool, since started: Date) async -> TapOutcome? {
        guard let config = tuyaReach.config else { return nil }
        let budget = config.settings.tapBudgetSeconds
        for _ in 0..<config.confirmReadAttempts {
            let remaining = budget - tuyaReach.now().timeIntervalSince(started) - config.confirmReadDelaySeconds
            guard remaining > 0 else { return nil }
            try? await Task.sleep(nanoseconds: UInt64(config.confirmReadDelaySeconds * Self.nanosecondsPerSecond))
            guard case .success(let decoded, let viaCloud) = await fetchStatus(for: id, timeout: remaining),
                  decoded[Self.tuyaPowerDp]?.boolValue == on else { continue }
            applyStatus(id, decoded: decoded, viaCloud: viaCloud, recordsRead: false)
            noteTuyaRead(id, power: on, via: viaCloud ? .cloud : .lan)
            return tuyaReach.records[id]?.unconfirmedWriteAt == nil ? .done : nil
        }
        return nil
    }

    nonisolated static let nanosecondsPerSecond: Double = 1_000_000_000

    /// A dp write (fan speed, a setting) that the device confirmed shows which path answered, and a
    /// confirmed power value is a read of it. A write that was only sent changes nothing here.
    func noteTuyaSetReply(_ device: Device, reply: [String: Any], values: [String: Any]) {
        guard isPlainTuya(device),
              let confirmed = Self.pathAttempts(reply).first(where: { $0.result == .confirmed }) else { return }
        if let power = values[Self.tuyaPowerDp] as? Bool {
            noteTuyaRead(device.id, power: power, via: confirmed.path)
        } else if confirmed.path == .lan {
            let now = tuyaReach.now()
            updateRecord(device.id) { $0.lanAnsweredAt = now }
        }
    }

    /// The line under the control after a tap: nothing when done; "Sent, not confirmed"; "Didn't
    /// respond · tried …"; or "Not responding" when no path was even tried.
    public func tuyaTapResultText(_ device: Device) -> ReachText? {
        guard let outcome = tuyaReach.outcomes[device.id] else { return nil }
        if case .didNotRespond(let tried) = outcome, tried.isEmpty { return ReachText(.notResponding) }
        return reachPresenter.tapResult(outcome)
    }

    // MARK: - Check again

    /// An on-demand probe: LAN status (falling back to the cloud), the cloud's own status, and a
    /// Bluetooth status read only when the device is heard now. The only Bluetooth read besides taps.
    /// If nothing answered, the decision flips to "not responding" at once instead of waiting for the hold.
    public func tuyaCheckAgain(_ device: Device) async {
        let id = device.id
        guard !tuyaReach.probing.contains(id), !tuyaReach.trying.contains(id) else { return }
        tuyaReach.probing.insert(id)
        if tuyaReach.outcomes[id] != nil { tuyaReach.outcomes[id] = nil }
        recomputeTuyaReach()
        let budget = tuyaReach.config?.settings.tapBudgetSeconds ?? Self.statusRequestTimeout
        let heard = tuyaNearby.contains(id)
        async let status = fetchStatus(for: id, timeout: budget)
        async let cloudRefresh: Void = refreshCloudStatus(timeout: budget)
        async let bluetooth = readBluetooth(id, wanted: heard, timeout: budget)
        let (read, btPower) = await (status, bluetooth)
        await cloudRefresh
        var answered = false
        if case .success(let decoded, let viaCloud) = read {
            // The cloud keeps an offline device's last values: that read is not painted (as in the poll).
            if !(viaCloud && cloudOnline[id] == false) { applyStatus(id, decoded: decoded, viaCloud: viaCloud, recordsRead: false) }
            noteTuyaRead(id, power: decoded[Self.tuyaPowerDp]?.boolValue, via: viaCloud ? .cloud : .lan)
            // A cloud answer is not the device's while the cloud calls it offline (noteTuyaRead ignores it too).
            answered = !viaCloud
        }
        if let btPower {
            noteTuyaRead(id, power: btPower.power, via: .bluetooth)
            answered = true
        }
        if cloudOnline[id] == true { answered = true }
        if !answered { noteTuyaProbeFailed(id) }
        tuyaReach.probing.remove(id)
        recomputeTuyaReach()
    }

    /// One Bluetooth status read; nil when not wanted (the device was not heard) or it failed.
    /// `power` inside is nil when the device answered without a power data point.
    private func readBluetooth(_ id: String, wanted: Bool, timeout: TimeInterval) async -> BluetoothRead? {
        guard wanted,
              let reply = try? await bridge.request(["cmd": NativeBridge.bluetoothStatusCommand, "id": id], timeout: timeout),
              reply["ok"] as? Bool == true, let raw = reply["dps"], let dps = try? Self.decodeDps(raw) else { return nil }
        return BluetoothRead(power: dps[Self.tuyaPowerDp]?.boolValue)
    }

    private struct BluetoothRead { let power: Bool? }
}
