import BriturnCloud
import Foundation
import HomeReach
import HomeSync
import os

/// One Briturn light row. `isOn` is nil until the cloud has reported a state.
struct BriturnRow: Identifiable, Equatable {
    let device: BriturnCloudDevice
    var isOn: Bool?
    /// Last state read from the cloud; nil until one arrives.
    var state: BriturnState?
    /// True when `state` was decoded from a Bluetooth advert rather than read from the cloud.
    var stateViaBLE = false
    /// True while the light's peripheral was heard recently: it can be commanded over Bluetooth
    /// even when the cloud lists it offline. Always false without Bluetooth.
    var bleLive = false
    /// True while `isOn`/`state` come from the last-launch cache and no fresh reading has replaced
    /// them yet. Drawn with an "updating" indicator.
    var stale = false
    /// The user's own name for the light (`LightAliasStore`); set on the rows `BriturnModel.groups`
    /// hands out. Identity and grouping keep using the cloud name.
    var alias: String?
    var id: String { device.canonicalID }
    /// What the user reads: their own name for the light, else the cloud's.
    var displayName: String { alias ?? device.name }
    /// Function name that marks a light as power-switchable (cloud-reported).
    static let powerFunction = "POWER"
    var canSwitch: Bool { device.supportsLighting && device.functions.contains(Self.powerFunction) }
    var supportsColour: Bool { device.supportsLighting && device.functions.contains(BriturnControlRange.colourFunction) }
    var supportsWhite: Bool { device.supportsLighting && device.functions.contains(BriturnControlRange.whiteFunction) }
    var supportsBrightness: Bool { supportsColour || supportsWhite }
}

/// One change to a light's look. Brightness rides along with colour and
/// white, as on the desktop, so touching either keeps the slider's level.
enum BriturnAdjustment: Equatable {
    case brightness(Int)
    case white(cct: Int, brightness: Int)
    case colour(BriturnColour.RGB, brightness: Int)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.brightness(a), .brightness(b)): return a == b
        case let (.white(a, b), .white(c, d)): return a == c && b == d
        case let (.colour(a, b), .colour(c, d)): return a == c && b == d
        default: return false
        }
    }

    /// Whether a light with these capabilities can take this change.
    func isSupported(by row: BriturnRow) -> Bool {
        switch self {
        case .brightness: return row.supportsBrightness
        case .white: return row.supportsWhite
        case .colour: return row.supportsColour
        }
    }
}

/// Counts, for one "Brightness" release, the lights that did not respond. Each light is settled once;
/// `failures` returns when all are.
@MainActor
final class LitTally {
    private var waiting: Set<String>
    private var failed = 0
    private var finished: CheckedContinuation<Int, Never>?

    /// Told of each light as it is settled.
    private let settled: (@MainActor (Bool) -> Void)?

    init(_ ids: Set<String>, settled: (@MainActor (Bool) -> Void)? = nil) {
        waiting = ids
        self.settled = settled
    }

    /// Lights `settled` has been told of.
    private var reported: Set<String> = []

    /// A light confirmed while its send is still running: progress only. It is settled when the send
    /// returns, so whoever waits for `failures` never goes on while the send still holds the model.
    func report(_ id: String) {
        guard waiting.contains(id), reported.insert(id).inserted else { return }
        settled?(true)
    }

    func settle(_ id: String, responded: Bool) {
        guard waiting.remove(id) != nil else { return }
        if !responded { failed += 1 }
        if reported.insert(id).inserted { settled?(responded) }
        if waiting.isEmpty {
            finished?.resume(returning: failed)
            finished = nil
        }
    }

    func failures() async -> Int {
        if waiting.isEmpty { return failed }
        return await withCheckedContinuation { finished = $0 }
    }
}

/// Briturn account, device list and power control. Independent of the Tuya
/// session: failures here set only `errorCode` below, never touch Tuya state.
@MainActor
final class BriturnModel: ObservableObject {
    enum Phase: Equatable {
        /// Config or settings unusable; carries a short code.
        case unavailable(String)
        case restoring
        case signedOut
        case signedIn(maskedEmail: String)
    }

    @Published private(set) var phase: Phase = .restoring {
        didSet { updateBLEScanning() }
    }
    @Published private(set) var rows: [BriturnRow] = [] {
        didSet { ble?.setCandidates(rows.filter { !$0.device.macAddress.isEmpty }.map(\.id)) }
    }
    @Published private(set) var errorCode: String?
    @Published private(set) var loading = false
    @Published private(set) var busyID: String? {
        didSet {
            guard busyID == nil else { return }
            let waiting = idleWaiters
            idleWaiters = []
            waiting.forEach { $0.resume() }
        }
    }
    /// Commands waiting for `busyID` to clear.
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    @Published private(set) var signingIn = false

    let defaultRegion: BriturnCloudRegion?
    let client: BriturnCloudClient?
    let settings: AppSettings?
    private var initialRefresh: Task<Void, Never>?
    /// Bluetooth route; nil when the plist has no `briturnBLEHeardSeconds` (cloud only).
    let ble: BriturnBLERoute?
    /// Whether the app is in front: Bluetooth scans only then.
    private var foreground = false
    /// Last good cloud reading per light, and when one last landed: what the launch cache holds.
    private let cache = BriturnCacheStore()
    private var cloudReadings: [String: BriturnState] = [:]
    private var lastReadAt: Date?
    /// When the app last got a reading from each light (cloud or Bluetooth), kept in the launch cache.
    /// Only a real reading stamps it; an optimistic switch does not.
    private(set) var lastSeen: [String: Date] = [:]
    /// The user's own light names, by `BriturnRow.id`.
    @Published var aliases: [String: String]
    let aliasStore: LightAliasStore
    /// Where a rename is stamped for sync, at the moment the user makes it.
    let ledger: SyncLedger
    /// The light an Identify is running on (see `BriturnModel+Identify`).
    @Published var identifyingID: String?
    /// The one quick retry after a launch read fails (spent once per sign-in).
    private var launchRetry: Task<Void, Never>?
    private var launchRetryUsed = false

    init(configResult: Result<BriturnCloudConfig, AppConfig.Failure>, settings: AppSettings?, ledger: SyncLedger) {
        self.settings = settings
        self.ledger = ledger
        aliasStore = LightAliasStore()
        aliases = aliasStore.load()
        let home = settings?.home
        ble = home?.briturnBLEHeardSeconds.map {
            BriturnBLERoute(heardWithin: $0, idleSeconds: home?.briturnBLEIdleSeconds,
                            ackTimeoutSeconds: home?.briturnBLEAckSeconds)
        }
        switch configResult {
        case .success(let config):
            client = BriturnCloudClient(config: config)
            defaultRegion = config.defaultRegion
            if settings == nil { phase = .unavailable("CONFIG_INVALID_settings") }
        case .failure(let failure):
            client = nil
            defaultRegion = nil
            switch failure {
            case .missing: phase = .unavailable("CONFIG_MISSING")
            case .invalid(let key): phase = .unavailable("CONFIG_INVALID_" + key)
            }
        }
        ble?.onUpdate = { [weak self] in self?.bleHeard() }
        if case .restoring = phase, let snapshot = cache.load() { adopt(snapshot) }
    }

    /// Shows the last launch's lights and readings, marked stale until a fresh read replaces them.
    private func adopt(_ snapshot: BriturnSnapshot) {
        lastReadAt = snapshot.savedAt
        lastSeen = Dictionary(snapshot.lights.compactMap { light in
            light.seenAt.map { (light.device.canonicalID, $0) }
        }, uniquingKeysWith: { first, _ in first })
        rows = snapshot.lights.map { light in
            let state = light.reading?.state
            if let state = state { cloudReadings[light.device.canonicalID] = state }
            var row = BriturnRow(device: light.device, isOn: state?.on, state: state)
            row.stale = state != nil
            return row
        }
        // `didSet` does not run inside init: hand Bluetooth the candidates by hand.
        ble?.setCandidates(rows.filter { !$0.device.macAddress.isEmpty }.map(\.id))
    }

    // MARK: - Session

    func start() async {
        guard case .restoring = phase, let client = client else { return }
        do {
            if let account = try await client.savedAccount() {
                phase = .signedIn(maskedEmail: account.maskedEmail)
                // Not awaited: start() runs in the launch spinner's task, which
                // SwiftUI cancels as soon as Home replaces the spinner.
                initialRefresh = Task { await refresh() }
            } else {
                forgetLights()
                phase = .signedOut
            }
        } catch {
            forgetLights()
            phase = .signedOut
            errorCode = Self.code(error)
        }
    }

    /// Waits for the refresh `start()` began (immediately when there was none),
    /// for callers that need the lights loaded, such as a Siri request.
    func settled() async { await initialRefresh?.value }

    func signIn(email: String, password: String, region: BriturnCloudRegion) async {
        guard let client = client else { return }
        signingIn = true
        defer { signingIn = false }
        do {
            let account = try await client.signIn(email: email, password: password, region: region)
            errorCode = nil
            launchRetryUsed = false
            phase = .signedIn(maskedEmail: account.maskedEmail)
            await refresh()
        } catch {
            errorCode = Self.code(error)
        }
    }

    func signOut() async {
        do { try await client?.signOut() } catch { errorCode = Self.code(error); return }
        forgetLights()
        launchRetryUsed = false
        errorCode = nil
        phase = .signedOut
    }

    /// Takes one light out of its cloud group (`group/update` with the rest). A group left with a
    /// single light is dismissed instead, so both lights become their own tiles. Membership is read
    /// from the cloud, so members this phone does not list are kept. True when the cloud accepted it.
    func removeFromGroup(id: String) async -> Bool {
        guard let client = client, let row = rows.first(where: { $0.id == id }),
              let groupID = row.device.groupID else { return false }
        let homeID = row.device.homeID
        do {
            let groups = try await client.groupMembership(homeID: homeID)
            let members = groups.first { $0.id == groupID }?.deviceIDs ?? []
            let rest = members.filter { $0 != row.device.deviceID }
            if rest.count >= 2 {
                try await client.updateGroup(homeID: homeID, groupID: groupID, deviceIDs: rest.sorted())
            } else {
                try await client.dismissGroup(homeID: homeID, groupID: groupID)
            }
            Self.routeLog.notice("MyHome: briturn ungroup id=\(Self.tail(id), privacy: .public) ok left=\(rest.count, privacy: .public)")
        } catch {
            Self.routeLog.notice("MyHome: briturn ungroup id=\(Self.tail(id), privacy: .public) failed")
            handle(error)
            return false
        }
        await refresh()
        return true
    }

    /// "Remove & reset": the cloud drops the light, then the list is reloaded. The light itself gets no
    /// reset command (Briturn's bytes are unknown). True when the cloud accepted it.
    func resetLight(id: String) async -> Bool {
        guard let client = client, let row = rows.first(where: { $0.id == id }) else { return false }
        do {
            try await client.resetDevice(row.device)
        } catch {
            Self.routeLog.notice("MyHome: briturn reset id=\(Self.tail(id), privacy: .public) failed")
            handle(error)
            return false
        }
        Self.routeLog.notice("MyHome: briturn reset id=\(Self.tail(id), privacy: .public) ok")
        rows.removeAll { $0.id == id }
        cloudReadings[id] = nil
        persistCache()
        await refresh()
        return true
    }

    /// Drops every light, reading and the launch cache (sign-out, rejected session, no account).
    private func forgetLights() {
        launchRetry?.cancel()
        launchRetry = nil
        rows = []
        cloudReadings = [:]
        lastSeen = [:]
        lastReadAt = nil
        cache.clear()
    }

    /// Writes the current device list and cloud readings to the launch cache.
    private func persistCache() {
        guard !rows.isEmpty else { cache.clear(); return }
        cache.save(BriturnSnapshot(savedAt: lastReadAt ?? Date(), devices: rows.map(\.device), readings: cloudReadings,
                                   seen: lastSeen))
    }

    // MARK: - Devices

    /// Reloads lights and their states. A failure keeps the last good rows.
    func refresh() async {
        guard case .signedIn = phase, let client = client else { return }
        loading = true
        defer { loading = false }
        // Lights already known (cached at launch, or from an earlier refresh) are read first:
        // that read needs nothing from the device sync, which is the slower call.
        let readEarly = !rows.isEmpty
        let earlyRead = readEarly ? await readStates(client: client) : false
        guard case .signedIn = phase else { return }   // the early read found the session rejected
        let alreadyRead = Set(rows.map(\.id))
        let devices: [BriturnCloudDevice]
        do {
            devices = try await client.syncDevices()
        } catch {
            handle(error)
            if !earlyRead { scheduleLaunchRetry() }
            return
        }
        // Publish the list first so a failed state read still shows the lights.
        let known = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rows = devices.map { device in
            var row = BriturnRow(device: device, isOn: known[device.canonicalID]?.isOn, state: known[device.canonicalID]?.state)
            row.stateViaBLE = known[device.canonicalID]?.stateViaBLE ?? false
            row.stale = known[device.canonicalID]?.stale ?? false
            row.bleLive = ble?.isLive(row.id) ?? false
            return row
        }
        let listed = Set(rows.map(\.id))
        cloudReadings = cloudReadings.filter { listed.contains($0.key) }
        persistCache()
        logGroupComposition()
        // Reconcile: after a good early read only lights it did not cover (new ones) are read.
        let unread = earlyRead ? devices.filter { !alreadyRead.contains($0.canonicalID) } : devices
        let read = unread.isEmpty && earlyRead ? true : await readStates(client: client, devices: unread)
        if !read && !earlyRead { scheduleLaunchRetry() }
    }

    /// One quick re-read after the launch read failed, instead of waiting a full poll. Spent once
    /// per sign-in; `pollStates` keeps its own guards (and a rejected session needs no retry).
    private func scheduleLaunchRetry() {
        guard !launchRetryUsed, case .signedIn = phase,
              let delay = settings?.launchReadRetrySeconds else { return }
        launchRetryUsed = true
        launchRetry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await self?.pollStates()
        }
    }

    /// Re-reads the states of the listed lights only (no device sync), as the
    /// desktop's status poll does. Skipped while a command is in flight.
    func pollStates() async {
        guard case .signedIn = phase, let client = client, busyID == nil, !loading, !rows.isEmpty else { return }
        await readStates(client: client)
    }

    /// When each light was last commanded from here.
    private var lastWriteAt: [String: Date] = [:]

    /// Paints fresh states. A read that started before, or lands within the
    /// readback lag of, a command to a light is dropped for that light: the
    /// cloud can still report the old value then. A queried light that sent
    /// no state is offline (as on the desktop): its power reads unknown, so
    /// it no longer counts as on.
    /// Reads `devices` (every row's light by default). Returns whether the cloud answered.
    @discardableResult
    private func readStates(client: BriturnCloudClient, devices: [BriturnCloudDevice]? = nil) async -> Bool {
        let startedAt = Date()
        do {
            let devices = devices ?? rows.map(\.device)
            // Each answer is painted as it arrives: one slow light must not hold up the others.
            _ = try await client.queryStates(devices: devices) { [weak self] asked, states in
                await self?.paint(asked, states: states, startedAt: startedAt)
            }
            // The cloud is never asked about these.
            paint(devices.filter(\.isBluetoothOnly), states: [:], startedAt: startedAt)
            refreshBLELive()
            errorCode = nil
            lastReadAt = Date()
            persistCache()
            return true
        } catch {
            handle(error)
            persistCache()   // what did arrive
            return false
        }
    }

    /// Paints one answer of a read that began at `startedAt` (see `readStates`).
    private func paint(_ devices: [BriturnCloudDevice], states: [String: BriturnState], startedAt: Date) {
        guard case .signedIn = phase else { return }
        let now = Date()
        for device in devices where device.supportsLighting {
            let id = device.canonicalID
            if let wrote = lastWriteAt[id], wrote > startedAt || now.timeIntervalSince(wrote) < readbackHoldOff {
                continue
            }
            if let state = states[id] {
                apply(state, to: id)
            } else if let heard = ble?.state(for: id) {
                // No cloud reading (offline) but heard over Bluetooth: show that.
                cloudReadings[id] = nil
                applyBLE(heard, to: id, cloudSilent: true)
            } else {
                cloudReadings[id] = nil
                update(id, nil)
            }
        }
    }

    /// Lights grouped by cloud group (else by name), for the grouped section.
    var groups: [BriturnGroup] { BriturnGroup.make(from: rows.map(aliased)) }

    /// Digits of the MAC shown beside a name; 0 when settings are unusable.
    var idSuffixLength: Int { settings?.briturnIdSuffixLength ?? 0 }

    func set(_ row: BriturnRow, to value: Bool) async {
        await set([row], to: value, busy: row.id)
    }

    /// One `control` call for every controllable light in the group.
    func set(_ group: BriturnGroup, to value: Bool) async {
        await set(group.controllable, to: value, busy: group.id)
    }

    // MARK: - Brightness, white and colour

    /// Layout numbers for the controls; nil when settings are unusable.
    var layout: HomeLayout? { settings?.home }

    /// How long a light's cloud readback may lag a command (the cloud state
    /// trails a publish): the confirm attempts times their delay. Controls
    /// ignore reported state for this long after a send.
    var readbackHoldOff: TimeInterval {
        guard let settings = settings else { return 0 }
        return Double(settings.statusConfirmAttempts) * settings.statusConfirmDelaySeconds
    }

    /// Each returns whether the cloud accepted the change, so a control can
    /// fall back to what the light reports when it did not.
    @discardableResult
    func adjust(_ row: BriturnRow, _ change: BriturnAdjustment) async -> Bool {
        await adjust([row], change, busy: row.id)
    }

    /// Like the group power toggle, this addresses every controllable member
    /// (the desktop group commands do the same), so a lit-looking group
    /// colour also reaches members that were left off.
    @discardableResult
    func adjust(_ group: BriturnGroup, _ change: BriturnAdjustment) async -> Bool {
        await adjust(group.controllable, change, busy: group.id)
    }

    /// One `control` call for every target that supports `change`. Not
    /// optimistic: `control` re-reads the lights itself, and its returned
    /// states are what the rows show.
    private func adjust(_ targets: [BriturnRow], _ change: BriturnAdjustment, busy: String) async -> Bool {
        // A power command in flight: the change goes out after it instead of being refused.
        while busyID != nil, !adjusting { await nextIdle() }
        if adjusting {
            // Another adjustment is still on its way: keep the newest change
            // per light and send it when that one lands, so a quick second drag
            // is not lost. This caller waits for its own outcome: the send in
            // flight says nothing about this change.
            let capable = targets.filter { $0.isControllable && change.isSupported(by: $0) }
            guard !capable.isEmpty else { return false }
            let tally = LitTally(Set(capable.map(\.id)))
            enqueue(capable, change, litOnly: false, busy: busy, tally: tally)
            return await tally.failures() == 0
        }
        adjusting = true
        defer { adjusting = false }
        let accepted = await sendAdjustment(targets, change, busy: busy)
        // A newer change queued for one of these lights decides what the caller is told.
        return await drainAdjustments(watching: Set(targets.map(\.id))) ?? accepted
    }

    /// Sets the brightness of the listed lights that are on, and of no other (the "Brightness" bar):
    /// Bluetooth only for a light whose advert since the last command says on, else the cloud, which
    /// reads first. Returns how many did not respond; a light found off is not one of them. `settled`
    /// hears of each light as it finishes, with whether it responded.
    func setLitBrightness(ids: [String], percent: Int, settled: (@MainActor (Bool) -> Void)? = nil) async -> Int {
        // A power command in flight: wait, so its lights are judged by its outcome.
        while busyID != nil, !adjusting { await nextIdle() }
        let targets = rows.filter { ids.contains($0.id) && $0.isControllable && $0.supportsBrightness }
        guard !targets.isEmpty else { return 0 }
        let tally = LitTally(Set(targets.map(\.id)), settled: settled)
        enqueue(targets, .brightness(percent), litOnly: true, busy: Self.litBusyID, tally: tally)
        if !adjusting {
            adjusting = true
            _ = await drainAdjustments(watching: [])
            adjusting = false
        }
        return await tally.failures()
    }

    /// `busyID` while a lit-only change is on its way.
    private static let litBusyID = "lit-brightness"

    /// Whether a power tap is refused now: another command is in flight. A brightness-bar send does
    /// not count, the tap waits for it (`set`).
    var powerBlocked: Bool { busyID != nil && busyID != Self.litBusyID }

    private func nextIdle() async {
        guard busyID != nil else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    /// Lights switched off while a brightness send still holds a change for them.
    private var litDropped: Set<String> = []

    /// Drops the brightness still waiting for these lights: they are being switched off.
    private func dropLitBrightness(_ targets: [BriturnRow]) {
        let ids = Set(targets.map(\.id))
        let dropped: (Pending) -> Bool = { $0.litOnly && ids.contains($0.row.id) }
        for entry in pending.filter(dropped) { entry.tally?.settle(entry.row.id, responded: true) }
        pending.removeAll(where: dropped)
        litDropped.formUnion(ids)
    }

    /// Lights that took a lit-only change over Bluetooth and have shown no reading since: their row
    /// still holds the old level.
    private var litUnread: Set<String> = []

    func awaitsReading(_ ids: [String]) -> Bool {
        ids.contains { id in litUnread.contains(id) && rows.first { $0.id == id }?.isOn == true }
    }

    /// Set while adjustments are being sent.
    private var adjusting = false

    /// One light's change waiting for the send in flight to land.
    private struct Pending {
        let row: BriturnRow
        let change: BriturnAdjustment
        /// Only a light that is on may take it.
        let litOnly: Bool
        let busy: String
        /// Set for a caller that counts the lights that did not respond.
        let tally: LitTally?
    }

    /// At most one entry of each kind (lit-only or not) per light, in order of arrival.
    private var pending: [Pending] = []

    private func enqueue(_ targets: [BriturnRow], _ change: BriturnAdjustment, litOnly: Bool,
                         busy: String, tally: LitTally?) {
        if litOnly { litDropped.subtract(targets.map(\.id)) }
        for target in targets {
            // A newer full change replaces whatever waits for the light; a newer brightness-bar level
            // replaces only an older one, so a waiting colour is not lost. A replaced change is not a
            // failure of its caller.
            let replaced: (Pending) -> Bool = { $0.row.id == target.id && ($0.litOnly || !litOnly) }
            for entry in pending.filter(replaced) { entry.tally?.settle(target.id, responded: true) }
            pending.removeAll(where: replaced)
            pending.append(Pending(row: target, change: change, litOnly: litOnly, busy: busy, tally: tally))
        }
    }

    /// Sends what is waiting, one batch per distinct change. Returns how the last batch holding one
    /// of `watching` ended; nil when none did.
    private func drainAdjustments(watching: Set<String>) async -> Bool? {
        var result: Bool?
        while let first = pending.first {
            let same: (Pending) -> Bool = {
                $0.change == first.change && $0.litOnly == first.litOnly && $0.tally === first.tally && $0.busy == first.busy
            }
            let batch = pending.filter(same)
            pending.removeAll(where: same)
            let accepted = await sendAdjustment(batch.map(\.row), first.change, busy: first.busy,
                                                litOnly: first.litOnly, tally: first.tally)
            // A brightness-bar batch never decides what another caller is told.
            if !first.litOnly, batch.contains(where: { watching.contains($0.row.id) }) { result = accepted }
        }
        return result
    }

    /// Whether Bluetooth may carry a lit-only change: the newest advert says on and was heard after
    /// the last command to the light.
    private func advertSaysLit(_ id: String) -> Bool {
        ble?.state(for: id)?.on == true && heardSinceCommand(id)
    }

    private func heardSinceCommand(_ id: String) -> Bool {
        guard let heard = ble?.heardAt(for: id) else { return false }
        return lastWriteAt[id].map { heard > $0 } ?? true
    }

    /// Waits, at most the configured time, until each light has advertised since its last command.
    private func awaitAdverts(_ ids: [String]) async {
        guard ble != nil else { return }
        let metrics = GlowTheme.metrics.litBrightness
        let deadline = Date().addingTimeInterval(metrics.advertWaitSeconds)
        while Date() < deadline, !ids.allSatisfy(heardSinceCommand) {
            do { try await Task.sleep(for: .seconds(metrics.advertPollSeconds)) } catch { return }
        }
    }

    private func sendAdjustment(_ targets: [BriturnRow], _ change: BriturnAdjustment, busy: String,
                                litOnly: Bool = false, tally: LitTally? = nil) async -> Bool {
        // A lit-only change may have waited: judge the lights as they are now.
        let asked = litOnly ? rows.filter { row in targets.contains { $0.id == row.id } } : targets
        let capable = asked.filter { $0.isControllable && change.isSupported(by: $0) }
        for target in targets where !capable.contains(where: { $0.id == target.id }) {
            tally?.settle(target.id, responded: false)
        }
        guard let client = client, busyID == nil, !capable.isEmpty else {
            for target in capable { tally?.settle(target.id, responded: false) }
            return false
        }
        busyID = busy
        defer { busyID = nil; persistCache() }
        guard litOnly else {
            return await transmit(capable, change, client: client, litOnly: false, heardOn: [], tally: tally)
        }
        // A Bluetooth-only light has no cloud pre-read: it needs an "on" advert newer than its last
        // command. One not heard since then is waited for, after the others have been sent.
        let late = capable.filter { $0.device.isBluetoothOnly && !advertSaysLit($0.id) }
        let ready = capable.filter { target in !late.contains { $0.id == target.id } }
        var accepted = false
        if !ready.isEmpty {
            accepted = await transmit(ready, change, client: client, litOnly: true,
                                      heardOn: Set(ready.map(\.id).filter(advertSaysLit)), tally: tally)
        }
        guard !late.isEmpty else { return accepted }
        await awaitAdverts(late.map(\.id))
        var lit: [BriturnRow] = []
        for target in late {
            if litDropped.contains(target.id) {
                tally?.settle(target.id, responded: true)
            } else if advertSaysLit(target.id), let row = rows.first(where: { $0.id == target.id }) {
                lit.append(row)
            } else {
                // A newer advert that says off is a skip; none at all is a light that did not respond.
                tally?.settle(target.id, responded: heardSinceCommand(target.id))
            }
        }
        guard !lit.isEmpty else { return accepted }
        let sent = await transmit(lit, change, client: client, litOnly: true, heardOn: Set(lit.map(\.id)), tally: tally)
        return accepted || sent
    }

    /// One send of `change` to `capable`, under `sendAdjustment`'s `busyID`.
    private func transmit(_ capable: [BriturnRow], _ change: BriturnAdjustment, client: BriturnCloudClient,
                          litOnly: Bool, heardOn: Set<String>, tally: LitTally?) async -> Bool {
        markWritten(capable)
        defer { markWritten(capable) }
        let command = LightCommand.adjust(change, litOnly: litOnly)
        let sequences = nextSequences(capable.map(\.id))
        // In-range lights take the change over Bluetooth (like the desktop's BLE-first route, no
        // readback; a write the light does not acknowledge is resent through the cloud); the rest
        // go to the cloud, whose reply paints their rows.
        let viaBLE = capable.filter { target in
            guard !litOnly || heardOn.contains(target.id) else { return false }
            let id = target.id
            return sendOverBLE(command, to: id, sequence: sequences[id] ?? 0,
                               finished: { tally?.settle(id, responded: $0) })
        }
        let notSent = capable.filter { target in !viaBLE.contains { $0.id == target.id } }
        let cloudTargets = notSent.filter { !$0.device.isBluetoothOnly }
        guard !cloudTargets.isEmpty else {
            // Only Bluetooth-only lights out of range were left: nothing could be sent.
            for target in notSent { tally?.settle(target.id, responded: false) }
            if notSent.isEmpty { errorCode = nil; return true }
            errorCode = Self.code(BriturnCloudError.deviceOffline)
            return false
        }
        for target in notSent where target.device.isBluetoothOnly { tally?.settle(target.id, responded: false) }
        logRoute(cloudTargets.map(\.id), via: "cloud")
        let started = Date()
        do {
            let states = try await cloudSend(change, client: client, devices: cloudTargets.map(\.device), onlyIfOn: litOnly) { ids in
                for id in ids { await tally?.report(id) }
            }
            logCloudControl(cloudTargets.map(\.id), since: started)
            for (id, state) in states { apply(state, to: id) }
            // A light the pre-read found off comes back with that reading; one missing did not answer.
            for target in cloudTargets { tally?.settle(target.id, responded: states[target.id] != nil) }
            errorCode = nil
            return true
        } catch {
            handle(error)
            for target in cloudTargets { tally?.settle(target.id, responded: false) }
            return false
        }
    }

    private func cloudSend(_ change: BriturnAdjustment, client: BriturnCloudClient,
                           devices: [BriturnCloudDevice], onlyIfOn: Bool,
                           onSettled: (@Sendable (Set<String>) async -> Void)? = nil) async throws -> [String: BriturnState] {
        switch change {
        case .brightness(let percent):
            return try await client.control(devices: devices, brightness: percent, onlyIfOn: onlyIfOn, onSettled: onSettled)
        case .white(let cct, let brightness):
            return try await client.control(devices: devices, brightness: brightness, white: true, cct: cct,
                                            onlyIfOn: onlyIfOn, onSettled: onSettled)
        case .colour(let rgb, let brightness):
            return try await client.control(devices: devices, color: rgb, brightness: brightness, onlyIfOn: onlyIfOn,
                                            onSettled: onSettled)
        }
    }

    /// What was sent to a light, so a failed Bluetooth delivery can be resent through the cloud.
    private enum LightCommand {
        case power(Bool)
        case adjust(BriturnAdjustment, litOnly: Bool)
    }

    private static let routeLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? String(describing: BriturnModel.self),
                                         category: "briturn")
    /// Trailing characters of a light id shown in the log.
    private static let logTailLength = 6
    private static func tail(_ id: String) -> String { String(id.suffix(logTailLength)) }

    /// Newest command number per light: a Bluetooth delivery result for an older one is not retried.
    private var commandSequence: [String: Int] = [:]
    /// How the newest Bluetooth command to each light really ended, for a caller that must know (a scene).
    let deliveries = LightDeliveries()

    /// Stamps a new command on each light and returns the numbers.
    private func nextSequences(_ ids: [String]) -> [String: Int] {
        var result: [String: Int] = [:]
        litUnread.subtract(ids)
        deliveries.forget(ids)
        for id in ids {
            let next = (commandSequence[id] ?? 0) + 1
            commandSequence[id] = next
            result[id] = next
        }
        return result
    }

    private func logRoute(_ ids: [String], via: String) {
        for id in ids { Self.routeLog.notice("MyHome: briturn route id=\(Self.tail(id), privacy: .public) via=\(via, privacy: .public)") }
    }

    private func logCloudControl(_ ids: [String], since started: Date) {
        let seconds = Date().timeIntervalSince(started)
        for id in ids {
            Self.routeLog.notice("MyHome: briturn cloud control id=\(Self.tail(id), privacy: .public) seconds=\(seconds, privacy: .public)")
        }
    }

    /// Sends `command` to the light over Bluetooth when it is in range (false: nothing sent, use the cloud).
    /// The light's acknowledgement arrives later through `bleDelivered`.
    /// `finished` says, after any cloud retry, whether the light took the command.
    private func sendOverBLE(_ command: LightCommand, to id: String, sequence: Int,
                             finished: (@MainActor (Bool) -> Void)? = nil) -> Bool {
        guard let ble = ble else { return false }
        let issued = Date()
        let delivered: (Bool) -> Void = { [weak self] ok in
            Task { @MainActor [weak self] in
                let took = await self?.bleDelivered(ok, id: id, sequence: sequence, command: command, issued: issued) ?? false
                self?.deliveries.finish(id, sequence: sequence, took: took)
                finished?(took)
            }
        }
        let sent: Bool
        switch command {
        case .power(let on):
            sent = ble.send(id, on: on, delivered: delivered)
        case .adjust(.brightness(let percent), _):
            sent = ble.send(id, brightness: percent, delivered: delivered)
        case .adjust(.white(let cct, let brightness), _):
            sent = ble.send(id, brightness: brightness, white: true, cct: cct, delivered: delivered)
        case .adjust(.colour(let rgb, let brightness), _):
            sent = ble.send(id, color: rgb, brightness: brightness, delivered: delivered)
        }
        guard sent else { return false }
        deliveries.begin(id, sequence: sequence, at: issued)
        logRoute([id], via: "ble")
        return true
    }

    /// The Bluetooth write reached its outcome. A failure resends the same command through the
    /// cloud, unless a newer command was issued for the light meanwhile, or the outcome comes so late that
    /// the app was suspended in between (then the retry is dropped: hours may have passed).
    /// False when the light did not take the command (a replaced one does not count as a failure).
    private func bleDelivered(_ ok: Bool, id: String, sequence: Int, command: LightCommand,
                              issued: Date) async -> Bool {
        let name = Self.tail(id)
        Self.routeLog.notice("MyHome: briturn ble delivered \(ok ? "ok" : "failed", privacy: .public) id=\(name, privacy: .public)")
        guard !ok else {
            if case .adjust(_, true) = command, commandSequence[id] == sequence { litUnread.insert(id) }
            return true
        }
        guard commandSequence[id] == sequence else {
            Self.routeLog.notice("MyHome: briturn cloud retry skipped(superseded) id=\(name, privacy: .public)")
            return true
        }
        if let ble, Date().timeIntervalSince(issued) > ble.longestOutcome {
            Self.routeLog.notice("MyHome: briturn cloud retry skipped(too late) id=\(name, privacy: .public)")
            clearUnconfirmed(id, sequence: sequence)
            return false
        }
        return await resendThroughCloud(command, to: id, sequence: sequence)
    }

    /// Sends a command the light did not take over Bluetooth once more, through the cloud. Returns whether it took it.
    private func resendThroughCloud(_ command: LightCommand, to id: String, sequence: Int) async -> Bool {
        let name = Self.tail(id)
        guard let client, let row = rows.first(where: { $0.id == id }) else { return false }
        if row.device.isBluetoothOnly {
            // No cloud route for a Bluetooth-only light: its state is unknown until it is heard again.
            Self.routeLog.notice("MyHome: briturn cloud retry skipped(bluetooth-only) id=\(name, privacy: .public)")
            update(id, nil)
            errorCode = Self.code(BriturnCloudError.deviceOffline)
            return false
        }
        Self.routeLog.notice("MyHome: briturn cloud retry sent id=\(name, privacy: .public)")
        let started = Date()
        do {
            let states: [String: BriturnState]
            switch command {
            case .power(let on): states = try await client.control(devices: [row.device], on: on, knownStates: cloudStates([id]))
            case .adjust(let change, let litOnly):
                states = try await cloudSend(change, client: client, devices: [row.device], onlyIfOn: litOnly)
            }
            logCloudControl([id], since: started)
            markWritten([row])
            // A newer command may have gone out while the retry was in flight: its result wins.
            guard commandSequence[id] == sequence else { return true }
            for (lightID, state) in states { apply(state, to: lightID) }
            return states[id] != nil
        } catch BriturnCloudError.commandUnconfirmed {
            Self.routeLog.notice("MyHome: briturn cloud retry unconfirmed id=\(name, privacy: .public)")
            clearUnconfirmed(id, sequence: sequence)
        } catch {
            // Live 2026-12-15: a group off reached one light; the other's Bluetooth write timed
            // out and its cloud retry failed (offline), yet the row kept the optimistic off.
            handle(error)
            clearUnconfirmed(id, sequence: sequence)
        }
        return false
    }

    /// Neither route confirmed the command: the light's power is unknown, not the value sent.
    /// Left alone when a newer command for the light has gone out since.
    private func clearUnconfirmed(_ id: String, sequence: Int) {
        guard commandSequence[id] == sequence else { return }
        update(id, nil)
    }

    /// States last read from the cloud (not from Bluetooth adverts) for `ids`, so a cloud on/off can
    /// skip its pre-read; a light with no such reading is left out and gets read first.
    private func cloudStates(_ ids: [String]) -> [String: BriturnState] {
        var states: [String: BriturnState] = [:]
        for row in rows where ids.contains(row.id) && !row.stateViaBLE {
            if let state = row.state { states[row.id] = state }
        }
        return states
    }

    private func apply(_ state: BriturnState, to id: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        litUnread.remove(id)
        rows[index].state = state
        rows[index].stateViaBLE = false
        rows[index].isOn = state.on
        rows[index].stale = false
        cloudReadings[id] = state
        lastSeen[id] = Date()
    }

    // MARK: - Bluetooth

    /// Called by the scene: Bluetooth scans only while the app is in front.
    func setForeground(_ active: Bool) {
        foreground = active
        updateBLEScanning()
        // Leaving the front drops every row's Bluetooth liveness at once.
        refreshBLELive()
    }

    /// Scans while in front and signed in (the first start raises the system's
    /// Bluetooth prompt); stops otherwise. Without a Bluetooth route: nothing.
    private func updateBLEScanning() {
        guard let ble = ble else { return }
        if foreground, case .signedIn = phase { ble.start() } else { ble.stop() }
    }

    /// Paints a Bluetooth advert state, but only where it cannot replace a
    /// cloud reading: the row has no state, already shows a Bluetooth one, the
    /// cloud lists the light offline, or the shown power was never read back
    /// (`BriturnAdvertPaint`). Not within the readback hold-off of a
    /// command (an advert from before it can still be in flight).
    /// `cloudSilent`: the cloud just answered nothing for this light, so its
    /// older cloud reading is stale and the advert may replace it. So is a reading kept from the last
    /// launch (`BriturnRow.stale`), which no cloud read has replaced yet.
    /// A power-only advert keeps the row's levels (`BriturnAdvertPaint.merged`).
    private func applyBLE(_ advert: BriturnState, to id: String, cloudSilent: Bool = false) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let row = rows[index]
        let state = BriturnAdvertPaint.merged(advert: advert, reading: row.state)
        // An advert is a real reading from the light, whether or not it replaces the shown state.
        lastSeen[id] = Date()
        let wrote = lastWriteAt[id]
        if let wrote, Date().timeIntervalSince(wrote) < readbackHoldOff { return }
        let heardSinceCommand = wrote.map { wrote in ble?.heardAt(for: id).map { $0 > wrote } ?? false } ?? true
        guard BriturnAdvertPaint.shouldPaint(advert: state, shown: row.isOn, reading: row.state,
                                             readingViaBLE: row.stateViaBLE, cloudOnline: row.device.online,
                                             cloudSilent: cloudSilent || row.stale,
                                             heardSinceCommand: heardSinceCommand) else { return }
        litUnread.remove(id)
        rows[index].state = state
        rows[index].stateViaBLE = true
        rows[index].isOn = state.on
        rows[index].stale = false
    }

    /// Which rows are in Bluetooth range right now (drives `isControllable`).
    private func refreshBLELive() {
        guard let ble = ble else { return }
        var updated = rows
        for index in updated.indices {
            let live = ble.isLive(updated[index].id)
            if updated[index].bleLive != live { updated[index].bleLive = live }
        }
        if updated != rows { rows = updated }
    }

    /// A batch of adverts arrived: refresh liveness and paint what they say.
    private func bleHeard() {
        guard let ble = ble else { return }
        refreshBLELive()
        for row in rows where row.bleLive {
            if let state = ble.state(for: row.id) { applyBLE(state, to: row.id) }
        }
    }

    /// Optimistic update, one send for all `targets`, then confirm.
    private func set(_ targets: [BriturnRow], to value: Bool, busy: String) async {
        // Another command in flight (a level, a colour, another light's power): this one waits for it
        // instead of being lost. Tiles are disabled meanwhile, so it comes from the voice or a scene.
        if busyID != nil {
            if !value { dropLitBrightness(targets) }
            while busyID != nil { await nextIdle() }
        }
        // A scene stopped while this waited sends nothing more.
        guard !Task.isCancelled, let client = client, let settings = settings, busyID == nil, !targets.isEmpty else { return }
        busyID = busy
        markWritten(targets)
        defer { busyID = nil; markWritten(targets); persistCache() }
        let previousByID = Dictionary(targets.map { target in (target.id, rows.first { $0.id == target.id }?.isOn) },
                                      uniquingKeysWith: { first, _ in first })
        for target in targets { update(target.id, value) }
        // Lights in Bluetooth range are switched directly (no cloud round trip, like the desktop's
        // BLE-first route); the rest go to the cloud. A BLE send is not read back: the adverts
        // that follow correct the optimistic value.
        let sequences = nextSequences(targets.map(\.id))
        let viaBLE = targets.filter { sendOverBLE(.power(value), to: $0.id, sequence: sequences[$0.id] ?? 0) }
        let notSent = targets.filter { target in !viaBLE.contains { $0.id == target.id } }
        // A Bluetooth-only light out of Bluetooth range cannot be reached at all: its tile goes back.
        let unreachable = notSent.filter(\.device.isBluetoothOnly)
        for target in unreachable { update(target.id, previousByID[target.id] ?? nil) }
        let cloudTargets = notSent.filter { !$0.device.isBluetoothOnly }
        guard !cloudTargets.isEmpty else {
            errorCode = unreachable.isEmpty ? nil : Self.code(BriturnCloudError.deviceOffline)
            return
        }
        logRoute(cloudTargets.map(\.id), via: "cloud")
        let started = Date()
        do {
            // control() sends, then re-reads once itself.
            let confirmed = try await client.control(devices: cloudTargets.map(\.device), on: value,
                                                     knownStates: cloudStates(cloudTargets.map(\.id)))
            logCloudControl(cloudTargets.map(\.id), since: started)
            for target in cloudTargets {
                if let state = confirmed[target.id] { apply(state, to: target.id) }
            }
            // control() returns only the lights that read back `value`. One left out still
            // shows the other value, or was not reached: re-read it rather than assume it switched.
            let unconfirmed = cloudTargets.filter { confirmed[$0.id] == nil }
            if unconfirmed.isEmpty {
                errorCode = nil
            } else {
                await confirm(unconfirmed, value, previous: previousByID, client: client, settings: settings)
            }
        } catch BriturnCloudError.commandUnconfirmed {
            await confirm(cloudTargets, value, previous: previousByID, client: client, settings: settings)
        } catch {
            handle(error)
            for target in cloudTargets { update(target.id, previousByID[target.id] ?? nil) }
        }
    }

    /// The cloud state lags a command: re-read (never re-send) until every
    /// light shows `value`, up to the configured attempts, then show the code.
    private func confirm(_ targets: [BriturnRow], _ value: Bool, previous: [String: Bool?],
                         client: BriturnCloudClient, settings: AppSettings) async {
        var lastRead: [String: Bool] = [:]
        func restoreUnconfirmed() {
            for target in targets where lastRead[target.id] != value {
                update(target.id, lastRead[target.id] ?? previous[target.id] ?? nil)
            }
        }
        for _ in 0..<settings.statusConfirmAttempts {
            do { try await Task.sleep(for: .seconds(settings.statusConfirmDelaySeconds)) } catch {
                restoreUnconfirmed()
                return
            }
            do {
                let states = try await client.answeredStates(devices: targets.map(\.device))
                for target in targets {
                    if let state = states[target.id] {
                        lastRead[target.id] = state.on
                        apply(state, to: target.id)
                    }
                }
                if targets.allSatisfy({ lastRead[$0.id] == value }) { errorCode = nil; return }
            } catch {
                handle(error)
                restoreUnconfirmed()
                return
            }
        }
        restoreUnconfirmed()
        errorCode = Self.code(BriturnCloudError.commandUnconfirmed)
    }

    /// Stamped when a command starts (drops reads already in flight) and
    /// again when it finishes (the hold-off covers the lag after the last send).
    private func markWritten(_ targets: [BriturnRow]) {
        let now = Date()
        for target in targets { lastWriteAt[target.id] = now }
    }

    private func update(_ id: String, _ value: Bool?) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].isOn = value
        rows[index].stale = false
    }

    /// A rejected session is dropped by the client; mirror that here.
    /// Diagnostic: each group as the phone holds it after a sync (MAC tails only, no secrets).
    private func logGroupComposition() {
        for group in groups {
            let members = group.rows.map { row in
                "\(Self.tail(row.id)) online=\(row.device.online) ble=\(row.bleLive) on=\(row.isOn.map(String.init) ?? "nil") grouped=\(row.device.groupName != nil)"
            }.joined(separator: "; ")
            Self.routeLog.notice("MyHome: briturn group \(group.title, privacy: .public) rows=\(group.rows.count, privacy: .public) [\(members, privacy: .public)]")
        }
    }

    private func handle(_ error: Error) {
        // A cancelled view task is not a failure worth showing.
        if Task.isCancelled || error is CancellationError { return }
        Self.routeLog.notice("MyHome: briturn error \(Self.code(error), privacy: .public)")
        errorCode = Self.code(error)
        if case BriturnCloudError.unauthorized = error {
            forgetLights()
            phase = .signedOut
        }
    }

    /// A command the light never confirmed (shown through `errorCode` like any other).
    func reportCommandUnconfirmed() { errorCode = Self.code(BriturnCloudError.commandUnconfirmed) }

    /// What the user reads: the client's plain-language description, not its code.
    static func code(_ error: Error) -> String {
        (error as? BriturnCloudError)?.errorDescription ?? error.localizedDescription
    }
}
