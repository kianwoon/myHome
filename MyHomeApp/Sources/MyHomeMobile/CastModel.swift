import CastControl
import Foundation
import KEFControl

/// Google Cast speakers (Google Home / Nest Mini) on the local network: saved
/// records, one refresh path and ordered writes with readback. A port of the
/// desktop's DeviceStore+Cast on the shared CastControl target; the guards are
/// the same (serial gate per speaker, last-intent-wins volume, reads older than
/// a newer write dropped, bounded settle poll after starting a stream,
/// back-off). A Cast speaker has no power state, so nothing here reports on/off.
@MainActor
final class CastModel: ObservableObject {
    @Published private(set) var records: [String: CastSpeakerRecord] = [:]
    @Published private(set) var readings: [String: CastReading] = [:]
    /// Why the last write on a speaker did not end confirmed; cleared by the next write.
    @Published private(set) var notes: [String: String] = [:]
    @Published private(set) var presets: [CastRadioPreset]

    let config: CastConfig
    private let persistence: CastConfigurationStore
    private let radio: CastRadioStore
    private let search: any CastYouTubeSearching
    private let makeClient: (CastSpeakerRecord) throws -> any CastClientProtocol
    private var gates: [String: CastSerialGate] = [:]
    private var volumeTokens: [String: Int] = [:]
    private var inFlight: Set<String> = []

    init(config: CastConfig = .fromDefaults(),
         persistence: CastConfigurationStore = CastConfigurationStore(),
         radio: CastRadioStore = CastRadioStore(),
         search: any CastYouTubeSearching = YouTubeSearch(),
         makeClient: ((CastSpeakerRecord) throws -> any CastClientProtocol)? = nil) {
        self.config = config
        self.persistence = persistence
        self.radio = radio
        self.search = search
        self.presets = radio.load()
        self.makeClient = makeClient ?? { try CastSwiftClient(record: $0, timeout: config.requestTimeout) }
        for record in persistence.load() {
            records[record.id] = record
            gates[record.id] = CastSerialGate()
        }
    }

    // MARK: - Lookup

    var sortedRecords: [CastSpeakerRecord] { records.values.sorted { $0.id < $1.id } }

    func record(_ id: String) -> CastSpeakerRecord? { records[id] }

    /// Last confirmed reading (may be stale, see `freshness`).
    func state(_ id: String) -> CastState? {
        readings[id].flatMap { $0.lastSuccess == nil ? nil : $0.state }
    }

    func isBusy(_ id: String) -> Bool { !(readings[id]?.pending.isEmpty ?? true) }

    func isReachable(_ id: String) -> Bool {
        guard let reading = readings[id] else { return false }
        return reading.lastSuccess != nil && reading.failures == 0
    }

    /// The last read failed (as opposed to not read yet).
    func hasFailed(_ id: String) -> Bool { (readings[id]?.failures ?? 0) > 0 }

    func freshness(_ id: String, now: Date = Date()) -> CastFreshness {
        guard let last = readings[id]?.lastSuccess else { return .never }
        return now.timeIntervalSince(last) > config.visibleRefreshInterval * 2 ? .stale : .fresh
    }

    /// The text to show when the speaker could not be read or the last write failed.
    func problem(_ id: String) -> String? {
        notes[id] ?? readings[id]?.lastError?.message
    }

    // MARK: - Records

    /// Adds or updates (the same stable device id is an endpoint update; the
    /// name and room are kept when the new values are empty).
    @discardableResult
    func add(_ incoming: CastSpeakerRecord) -> CastSpeakerRecord {
        var record = incoming
        if let existing = records[incoming.id] {
            if record.name.trimmingCharacters(in: .whitespaces).isEmpty { record.name = existing.name }
            if record.room.trimmingCharacters(in: .whitespaces).isEmpty { record.room = existing.room }
        }
        records[record.id] = record
        if gates[record.id] == nil { gates[record.id] = CastSerialGate() }
        save()
        return record
    }

    /// A blank name is ignored (the speaker keeps the one it has).
    func update(_ id: String, room: String? = nil, name: String? = nil) {
        guard var record = records[id] else { return }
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

    /// Every speaker now, ignoring back-off (pull to refresh).
    func refreshAll() async {
        await withTaskGroup(of: Void.self) { group in
            for id in records.keys.sorted() { group.addTask { await self.refresh(id, manual: true) } }
        }
    }

    /// Reads one speaker. `manual` bypasses back-off once. A stale response
    /// never overwrites a newer write.
    @discardableResult
    func refresh(_ id: String, manual: Bool = false) async -> Bool {
        // One read per speaker at a time: background starts must not pile up behind a slow one.
        guard let record = records[id], inFlight.insert(id).inserted else { return false }
        defer { inFlight.remove(id) }
        var reading = readings[id] ?? CastReading()
        let now = Date()
        if !manual, let next = reading.nextAttempt, now < next { return false }
        guard reading.pending.isEmpty else { return false }
        reading.lastAttempt = now
        readings[id] = reading
        let generation = reading.generation
        do {
            let client = try makeClient(record)
            let gate = gates[id] ?? CastSerialGate()
            applyRead(id, state: try await gate.run { try await client.fetchState() }, generation: generation)
            return true
        } catch {
            recordFailure(id, error: error)
            return false
        }
    }

    private func applyRead(_ id: String, state: CastState, generation: Int) {
        guard var reading = readings[id] else { return }
        reading.lastSuccess = Date()
        reading.lastError = nil
        reading.failures = 0
        reading.nextAttempt = nil
        // A read that began before a newer write is dropped (stale response).
        if reading.generation == generation { reading.state = state }
        readings[id] = reading
    }

    private func recordFailure(_ id: String, error: Error) {
        var reading = readings[id] ?? CastReading()
        reading.lastError = (error as? CastError) ?? .unreachable
        reading.failures += 1
        reading.nextAttempt = Date().addingTimeInterval(config.backoff(afterFailures: reading.failures))
        readings[id] = reading
    }

    // MARK: - Radio

    /// Plays a saved station (remembered as the last one played).
    @discardableResult
    func play(_ id: String, preset: CastRadioPreset) async -> CastWriteOutcome {
        guard let source = preset.source else { return await finish(id, .failed(.unplayableSource)) }
        return await write(id, .playMedia(source))
    }

    // MARK: - Writes

    /// Sends one action, then performs ONE bounded readback. A successful send
    /// alone never confirms; the requested value is never published before it
    /// is read back.
    @discardableResult
    func write(_ id: String, _ action: CastAction) async -> CastWriteOutcome {
        await finish(id, await send(id, action))
    }

    private func finish(_ id: String, _ outcome: CastWriteOutcome) async -> CastWriteOutcome {
        switch outcome {
        case .confirmed, .superseded: notes[id] = nil
        case .mismatch: notes[id] = String(localized: "speaker.note.mismatch")
        case .unconfirmed: notes[id] = String(localized: "speaker.note.unconfirmed")
        case .failed(let error): notes[id] = error.message
        }
        return outcome
    }

    private func send(_ id: String, _ requested: CastAction) async -> CastWriteOutcome {
        guard records[id] != nil else { return .failed(.unreachable) }
        var action = requested
        if case .playSearch(let query) = requested {
            guard let source = try? await search.firstVideo(for: query) else { return .failed(.searchFailed(query)) }
            action = .playMedia(source)
        }
        guard let record = records[id] else { return .failed(.unreachable) }
        if case .volume(let value) = action, !config.volumeRange.contains(value) {
            return .failed(.volumeOutOfRange(config.volumeRange))
        }
        if case .playMedia(let source) = action, let preset = presets.first(where: { $0.url == source.url.absoluteString }) {
            radio.lastPlayed = preset.id
        }
        let client: any CastClientProtocol
        do { client = try makeClient(record) } catch { return .failed((error as? CastError) ?? .invalidAddress) }
        let gate = gates[id] ?? CastSerialGate()

        var reading = readings[id] ?? CastReading()
        var token = 0
        if case .volume = action { token = (volumeTokens[id] ?? 0) + 1; volumeTokens[id] = token }
        reading.generation += 1
        reading.pending.insert(action.control)
        readings[id] = reading
        let generation = reading.generation
        defer { readings[id]?.pending.remove(action.control) }

        let sent: Bool
        do {
            sent = try await gate.run { @MainActor [weak self] () throws -> Bool in
                // Last intent wins: a newer volume change replaces this one before it is sent.
                if case .volume = action, self?.volumeTokens[id] != token { return false }
                try await Self.perform(action, client: client)
                return true
            }
        } catch {
            let err = (error as? CastError) ?? .unreachable
            readings[id]?.lastError = err
            return .failed(err)
        }
        guard sent else { return .superseded }

        try? await Task.sleep(nanoseconds: UInt64(config.readbackDelay * 1_000_000_000))
        // A started stream needs a few seconds to buffer: poll (bounded) until the readback matches.
        var isPlay = false
        if case .playMedia = action { isPlay = true }
        let deadline = Date().addingTimeInterval(isPlay ? config.playSettleTimeout : 0)
        do {
            var state = try await gate.run { try await client.fetchState() }
            while isPlay, action.matches(state) != true, Date() < deadline, readings[id]?.generation == generation {
                try? await Task.sleep(nanoseconds: UInt64(config.playSettleInterval * 1_000_000_000))
                state = try await gate.run { try await client.fetchState() }
            }
            applyRead(id, state: state, generation: generation)
            // A newer write overtook this one: its readback speaks for the speaker, not ours.
            if readings[id]?.generation != generation { return .superseded }
            switch action.matches(state) {
            case .some(true): return .confirmed(state)
            case .some(false): return .mismatch(state)
            case .none: return .unconfirmed(String(localized: "speaker.note.unconfirmed"))
            }
        } catch {
            return .unconfirmed((error as? CastError)?.message ?? String(localized: "speaker.note.unconfirmed"))
        }
    }

    nonisolated private static func perform(_ action: CastAction, client: any CastClientProtocol) async throws {
        switch action {
        case .volume(let value): try await client.setVolume(value)
        case .mute(let value): try await client.setMuted(value)
        case .play, .pause, .stop: try await client.transport(action)
        case .playMedia(let source): try await client.play(source)
        case .playSearch: throw CastError.unplayableSource   // resolved to playMedia before sending
        }
    }
}

typealias CastSerialGate = KEFSerialGate
