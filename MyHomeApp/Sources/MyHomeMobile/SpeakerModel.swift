import Foundation
import KEFControl

/// KEF LS50 Wireless II speakers on the local network: saved records, one
/// refresh path and ordered writes with readback. A port of the desktop's
/// DeviceStore+KEF on the shared KEFControl target; the guards are the same
/// (serial gate per speaker, last-intent-wins volume, reads older than a
/// newer write dropped, standby blocks volume/mute, bounded power
/// settle, back-off, Bonjour rediscovery when a saved address goes quiet).
@MainActor
final class SpeakerModel: ObservableObject {
    @Published private(set) var records: [String: KEFSpeakerRecord] = [:]
    @Published private(set) var readings: [String: KEFReading] = [:]
    /// Why the last write on a speaker did not end confirmed; cleared by the next write.
    @Published private(set) var notes: [String: String] = [:]

    let config: KEFConfig
    private let persistence: KEFConfigurationStore
    private let makeClient: (String) throws -> any KEFClientProtocol
    private let discover: @Sendable () async -> [KEFDiscoveredSpeaker]
    private var gates: [String: KEFSerialGate] = [:]
    private var volumeTokens: [String: Int] = [:]
    /// The newest input write (its generation) on each speaker, until that write has ended.
    private var inputWrites: [String: Int] = [:]
    private var rediscovery: Task<[KEFDiscoveredSpeaker], Never>?
    private var lastRediscovery: Date?
    private var inFlight: Set<String> = []

    init(config: KEFConfig = .fromDefaults(),
         persistence: KEFConfigurationStore = KEFConfigurationStore(),
         makeClient: @escaping (String) throws -> any KEFClientProtocol = { try KEFClient(host: $0) },
         discover: @escaping @Sendable () async -> [KEFDiscoveredSpeaker] = { await KEFDiscovery.discover() }) {
        self.config = config
        self.persistence = persistence
        self.makeClient = makeClient
        self.discover = discover
        for record in persistence.load() {
            records[record.id] = record
            gates[record.id] = KEFSerialGate()
        }
    }

    // MARK: - Lookup

    var sortedRecords: [KEFSpeakerRecord] { records.values.sorted { $0.id < $1.id } }

    func record(_ id: String) -> KEFSpeakerRecord? { records[id] }

    /// Last confirmed reading (may be stale, see `freshness`).
    func state(_ id: String) -> KEFState? {
        readings[id].flatMap { $0.lastSuccess == nil ? nil : $0.state }
    }

    /// Active is on, standby is off; nil while unknown or unreachable.
    func isOn(_ id: String) -> Bool? {
        guard let reading = readings[id], reading.lastSuccess != nil, reading.failures == 0 else { return nil }
        switch reading.state.power {
        case .active?: return true
        case .standby?: return false
        default: return nil
        }
    }

    func isBusy(_ id: String) -> Bool { !(readings[id]?.pending.isEmpty ?? true) }

    func isReachable(_ id: String) -> Bool {
        guard let reading = readings[id] else { return false }
        return reading.lastSuccess != nil && reading.failures == 0
    }

    /// The last read failed (as opposed to not read yet).
    func hasFailed(_ id: String) -> Bool { (readings[id]?.failures ?? 0) > 0 }

    func freshness(_ id: String, now: Date = Date()) -> KEFFreshness {
        guard let last = readings[id]?.lastSuccess else { return .never }
        return now.timeIntervalSince(last) > config.visibleRefreshInterval * 2 ? .stale : .fresh
    }

    /// Highest volume the controls may use for this speaker.
    func volumeCeiling(_ id: String) -> Int {
        min(state(id)?.maxVolume ?? config.volumeRange.upperBound, config.volumeRange.upperBound)
    }

    /// The text to show when the speaker could not be read or the last write failed.
    func problem(_ id: String) -> String? {
        notes[id] ?? readings[id]?.lastError?.message
    }

    // MARK: - Records

    /// Verified read-only identity check; unsupported models are refused.
    func testConnection(address: String) async throws -> KEFIdentity {
        let identity = try await makeClient(address).fetchIdentity()
        guard identity.isSupportedModel else { throw KEFError.unsupportedModel(identity.model) }
        return identity
    }

    /// Adds or updates (the same stable identity is an endpoint update; the
    /// name and room are kept when the new values are empty).
    @discardableResult
    func add(identity: KEFIdentity, address: String, name: String, room: String) -> KEFSpeakerRecord {
        let existing = records[identity.deviceID]
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let trimmedRoom = room.trimmingCharacters(in: .whitespaces)
        let record = KEFSpeakerRecord(
            identity: identity, address: address,
            name: !trimmedName.isEmpty ? trimmedName : (existing?.name ?? identity.model),
            room: !trimmedRoom.isEmpty ? trimmedRoom : (existing?.room ?? ""))
        records[record.id] = record
        if gates[record.id] == nil { gates[record.id] = KEFSerialGate() }
        save()
        return record
    }

    /// A blank name is ignored (the speaker keeps the one it has).
    func update(_ id: String, address: String? = nil, room: String? = nil, name: String? = nil) {
        guard var record = records[id] else { return }
        if let address { record.address = address }
        if let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty { record.name = name }
        if let room { record.room = room }
        records[id] = record
        save()
    }

    /// Removes only the local configuration; the speaker itself is untouched.
    func remove(_ id: String) {
        records[id] = nil
        readings[id] = nil
        notes[id] = nil
        gates[id] = nil
        volumeTokens[id] = nil
        save()
    }

    private func save() { persistence.save(Array(records.values)) }

    // MARK: - Refresh

    /// Starts a due-only / forced read without waiting for it (see `HomeContext.refresh`).
    func refreshDueInBackground() { Task { await refreshDue() } }
    func refreshAllInBackground() { Task { await refreshAll() } }

    /// One poll step: every speaker whose own interval has elapsed.
    func refreshDue() async {
        let now = Date()
        let due = records.keys.sorted().filter { id in
            guard let last = readings[id]?.lastAttempt else { return true }
            return now.timeIntervalSince(last) >= config.visibleRefreshInterval
        }
        await withTaskGroup(of: Void.self) { group in
            for id in due { group.addTask { await self.refresh(id) } }
        }
    }

    /// Every speaker now, ignoring back-off and the re-scan cooldown (pull to refresh).
    func refreshAll() async {
        await withTaskGroup(of: Void.self) { group in
            for id in records.keys.sorted() {
                group.addTask { await self.refresh(id, manual: true, userInitiated: true) }
            }
        }
    }

    /// Reads one speaker. `manual` bypasses back-off once. A stale response
    /// never overwrites a newer write. `userInitiated` also bypasses the
    /// re-scan cooldown.
    @discardableResult
    func refresh(_ id: String, manual: Bool = false, userInitiated: Bool = false) async -> Bool {
        // One read per speaker at a time: background starts must not pile up behind a slow one.
        guard let record = records[id], inFlight.insert(id).inserted else { return false }
        defer { inFlight.remove(id) }
        var reading = readings[id] ?? KEFReading()
        let now = Date()
        if !manual, let next = reading.nextAttempt, now < next { return false }
        guard reading.pending.isEmpty else { return false }
        reading.lastAttempt = now
        readings[id] = reading
        let generation = reading.generation
        do {
            let state = try await read(record)
            applyRead(id, state: state, generation: generation)
            return true
        } catch {
            recordFailure(id, error: error, generation: generation)
            // Any failure: the old IP may now belong to a device that answers
            // HTTP. The move itself still needs a MAC match.
            startRediscovery(id, failedAddress: record.address, manual: userInitiated)
            return false
        }
    }

    /// Whether the speaker answers now: takes the result of a read already running, else reads it past
    /// the back-off. True only when the answer includes the power state, which a speaker that is still
    /// starting up can leave out.
    func answersNow(_ id: String) async -> Bool {
        let asked = Date()
        while inFlight.contains(id) {
            do { try await Task.sleep(nanoseconds: UInt64(config.readbackDelay * 1_000_000_000)) } catch { return false }
        }
        if let last = readings[id]?.lastSuccess, last >= asked { return isOn(id) != nil }
        return await refresh(id, manual: true, userInitiated: true) && isOn(id) != nil
    }

    private func read(_ record: KEFSpeakerRecord) async throws -> KEFState {
        let client = try makeClient(record.address)
        let gate = gates[record.id] ?? KEFSerialGate()
        do {
            return try await gate.run { try await client.fetchState() }
        } catch let error as KEFError where error == .timeout || error == .unreachable {
            try? await Task.sleep(nanoseconds: UInt64(config.readbackDelay * 1_000_000_000))
            return try await gate.run { try await client.fetchState() }
        }
    }

    private func applyRead(_ id: String, state: KEFState, generation: Int) {
        guard var reading = readings[id] else { return }
        reading.lastSuccess = Date()
        reading.lastError = nil
        reading.failures = 0
        reading.nextAttempt = nil
        // A read that began before a newer write is dropped (stale response).
        if reading.generation == generation {
            var merged = state
            if merged.maxVolume == nil { merged.maxVolume = reading.state.maxVolume }
            reading.state = merged
        }
        readings[id] = reading
    }

    private func recordFailure(_ id: String, error: Error, generation: Int) {
        var reading = readings[id] ?? KEFReading()
        reading.lastError = (error as? KEFError) ?? .malformedResponse
        reading.failures += 1
        reading.nextAttempt = Date().addingTimeInterval(config.backoff(afterFailures: reading.failures))
        readings[id] = reading
    }

    // MARK: - Rediscovery

    /// The speaker stopped answering at its saved address, usually a new DHCP
    /// lease. Detached so a poll never waits on a Bonjour browse. A running
    /// scan is joined; otherwise one starts at most once per
    /// `rediscoveryCooldown` (`manual` bypasses it).
    @discardableResult
    func startRediscovery(_ id: String, failedAddress: String, manual: Bool) -> Task<Void, Never>? {
        let scan: Task<[KEFDiscoveredSpeaker], Never>
        if let running = rediscovery {
            scan = running
        } else {
            let now = Date()
            if !manual, let last = lastRediscovery, now.timeIntervalSince(last) < config.rediscoveryCooldown { return nil }
            lastRediscovery = now
            let discover = discover
            scan = Task { [weak self] in
                let found = await discover()
                self?.rediscovery = nil
                return found
            }
            rediscovery = scan
        }
        return Task { [weak self] in
            let found = await scan.value
            await self?.applyRediscovery(id, failedAddress: failedAddress, found: found)
        }
    }

    /// Moves the record only when the SAME speaker (MAC-verified by
    /// discovery) now answers elsewhere and nothing changed the record
    /// meanwhile; then reads once.
    private func applyRediscovery(_ id: String, failedAddress: String, found: [KEFDiscoveredSpeaker]) async {
        guard let record = records[id], record.address == failedAddress,
              let match = found.first(where: { $0.id == id }), match.address != failedAddress else { return }
        update(id, address: match.address)
        readings[id]?.nextAttempt = nil
        await refresh(id)
    }

    // MARK: - Writes

    func setPower(_ id: String, _ on: Bool) async {
        _ = await write(id, .power(on))
    }

    /// Sends one action, then performs ONE bounded readback. HTTP success
    /// alone never confirms; the requested value is never published before
    /// it is read back.
    @discardableResult
    func write(_ id: String, _ action: KEFAction) async -> KEFWriteOutcome {
        let outcome = await send(id, action)
        switch outcome {
        case .confirmed, .superseded: notes[id] = nil
        case .mismatch: notes[id] = String(localized: "speaker.note.mismatch")
        case .unconfirmed: notes[id] = String(localized: "speaker.note.unconfirmed")
        case .failed(let error): notes[id] = error.message
        }
        return outcome
    }

    private func send(_ id: String, _ action: KEFAction) async -> KEFWriteOutcome {
        guard let record = records[id] else { return .failed(.unreachable) }
        var reading = readings[id] ?? KEFReading()
        guard reading.lastSuccess != nil else { return .failed(.unreachable) }
        if action.requiresActive, reading.state.power != .active { return .failed(.standbyBlocksWrite) }
        if case .volume(let value) = action {
            let range = config.volumeRange.lowerBound...volumeCeiling(id)
            guard range.contains(value) else { return .failed(.volumeOutOfRange(range)) }
        }
        let client: any KEFClientProtocol
        do { client = try makeClient(record.address) } catch { return .failed((error as? KEFError) ?? .invalidAddress) }
        let gate = gates[id] ?? KEFSerialGate()

        if action == .power(true), inputWrites[id] != nil {
            guard await inputWriteEnded(id) else { return .superseded }
            reading = readings[id] ?? reading
        }

        var token = 0
        if case .volume = action { token = (volumeTokens[id] ?? 0) + 1; volumeTokens[id] = token }
        reading.generation += 1
        reading.pending.insert(action.control)
        readings[id] = reading
        let generation = reading.generation
        if action.control == .input { inputWrites[id] = generation }
        defer {
            readings[id]?.pending.remove(action.control)
            if inputWrites[id] == generation { inputWrites[id] = nil }
        }

        let sent: Bool
        do {
            sent = try await gate.run { @MainActor [weak self] () throws -> Bool in
                if case .volume = action, self?.volumeTokens[id] != token { return false }
                try await Self.perform(action, client: client)
                return true
            }
        } catch {
            let err = (error as? KEFError) ?? .malformedResponse
            readings[id]?.lastError = err
            return .failed(err)
        }
        guard sent else { return .superseded }

        try? await Task.sleep(nanoseconds: UInt64(config.readbackDelay * 1_000_000_000))
        // Power transitions are slow on this speaker (an input chosen in standby is one too): poll (bounded) until the readback matches.
        do {
            var state = try await gate.run { try await client.fetchState() }
            let changesPower = action.control == .power || (action.control == .input && state.power == .standby)
            let deadline = Date().addingTimeInterval(changesPower ? config.powerSettleTimeout : 0)
            while changesPower, action.matches(state) != true, Date() < deadline, readings[id]?.generation == generation {
                try? await Task.sleep(nanoseconds: UInt64(config.powerSettleInterval * 1_000_000_000))
                state = try await gate.run { try await client.fetchState() }
            }
            applyRead(id, state: state, generation: generation)
            // A newer write overtook this one: its readback speaks for the speaker, not ours.
            if readings[id]?.generation != generation { return .superseded }
            guard let matches = action.matches(state) else { return .unconfirmed(String(localized: "speaker.note.unconfirmed")) }
            return matches ? .confirmed(state) : .mismatch(state)
        } catch {
            return .unconfirmed((error as? KEFError)?.message ?? String(localized: "speaker.note.unconfirmed"))
        }
    }

    /// Holds an "on" while an input write is under way: that write may be waking the speaker, and a power write
    /// would take it off the input. False when a newer write replaced the "on". (On the Mac every write to a
    /// device already waits for the one before it.)
    private func inputWriteEnded(_ id: String) async -> Bool {
        let asked = readings[id]?.generation
        readings[id]?.pending.insert(.power)
        defer { readings[id]?.pending.remove(.power) }
        while inputWrites[id] != nil {
            do { try await Task.sleep(nanoseconds: UInt64(config.readbackDelay * 1_000_000_000)) } catch { return false }
            if readings[id]?.generation != asked { return false }
        }
        return true
    }

    nonisolated private static func perform(_ action: KEFAction, client: any KEFClientProtocol) async throws {
        switch action {
        case .power(let on): try await client.setPower(on)
        case .volume(let value): try await client.setVolume(value)
        case .mute(let value): try await client.setMuted(value)
        case .input(let value): try await client.setInput(value)
        }
    }
}
