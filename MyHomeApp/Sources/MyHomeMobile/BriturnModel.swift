import BriturnCloud
import Foundation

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
    var id: String { device.canonicalID }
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
    @Published private(set) var busyID: String?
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
    /// The one quick retry after a launch read fails (spent once per sign-in).
    private var launchRetry: Task<Void, Never>?
    private var launchRetryUsed = false

    init(configResult: Result<BriturnCloudConfig, AppConfig.Failure>, settings: AppSettings?) {
        self.settings = settings
        ble = settings?.home.briturnBLEHeardSeconds.map { BriturnBLERoute(heardWithin: $0) }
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

    /// Drops every light, reading and the launch cache (sign-out, rejected session, no account).
    private func forgetLights() {
        launchRetry?.cancel()
        launchRetry = nil
        rows = []
        cloudReadings = [:]
        lastReadAt = nil
        cache.clear()
    }

    /// Writes the current device list and cloud readings to the launch cache.
    private func persistCache() {
        guard !rows.isEmpty else { cache.clear(); return }
        cache.save(BriturnSnapshot(savedAt: lastReadAt ?? Date(), devices: rows.map(\.device), readings: cloudReadings))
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
            let states = try await client.queryStates(devices: devices)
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
            refreshBLELive()
            errorCode = nil
            lastReadAt = now
            persistCache()
            return true
        } catch {
            handle(error)
            return false
        }
    }

    /// Lights grouped by cloud group (else by name), for the grouped section.
    var groups: [BriturnGroup] { BriturnGroup.make(from: rows) }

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
        if busyID != nil {
            // Another adjustment is still on its way: keep only the newest
            // change and send it when that one lands, so a quick second drag
            // is not lost. A power command in flight still refuses it.
            guard adjusting else { return false }
            queuedAdjustment = (targets, change, busy)
            return true
        }
        adjusting = true
        defer { adjusting = false }
        var accepted = await sendAdjustment(targets, change, busy: busy)
        while let next = queuedAdjustment {
            queuedAdjustment = nil
            accepted = await sendAdjustment(next.targets, next.change, busy: next.busy)
        }
        return accepted
    }

    /// Set while adjustments are being sent; the newest one waiting to go.
    private var adjusting = false
    private var queuedAdjustment: (targets: [BriturnRow], change: BriturnAdjustment, busy: String)?

    private func sendAdjustment(_ targets: [BriturnRow], _ change: BriturnAdjustment, busy: String) async -> Bool {
        let capable = targets.filter { $0.isControllable && change.isSupported(by: $0) }
        guard let client = client, busyID == nil, !capable.isEmpty else { return false }
        busyID = busy
        markWritten(capable)
        defer { busyID = nil; markWritten(capable); persistCache() }
        // In-range lights take the change over Bluetooth (like the desktop's BLE-first route, no
        // readback); the rest go to the cloud, whose reply paints their rows.
        let viaBLE = capable.filter { sendOverBLE(change, to: $0.id) }
        scheduleBLEConfirm(viaBLE.map(\.id), command: .adjust(change))
        let cloudTargets = capable.filter { target in !viaBLE.contains { $0.id == target.id } }
        guard !cloudTargets.isEmpty else { errorCode = nil; return true }
        do {
            let states = try await cloudSend(change, client: client, devices: cloudTargets.map(\.device))
            for (id, state) in states { apply(state, to: id) }
            errorCode = nil
            return true
        } catch {
            handle(error)
            return false
        }
    }

    private func cloudSend(_ change: BriturnAdjustment, client: BriturnCloudClient,
                           devices: [BriturnCloudDevice]) async throws -> [String: BriturnState] {
        switch change {
        case .brightness(let percent):
            return try await client.control(devices: devices, brightness: percent)
        case .white(let cct, let brightness):
            return try await client.control(devices: devices, brightness: brightness, white: true, cct: cct)
        case .colour(let rgb, let brightness):
            return try await client.control(devices: devices, color: rgb, brightness: brightness)
        }
    }

    /// What was sent over Bluetooth, so the confirm step can tell whether the light took it.
    private enum BLECommand { case power(Bool), adjust(BriturnAdjustment) }

    /// A Bluetooth send is queued, not acknowledged. After `briturnBLEConfirmSeconds`, a light whose
    /// advert does not show the change (power: the new on/off; a look change: any change from the
    /// advert at send time) gets the same command through the cloud. No setting: no retry.
    private func scheduleBLEConfirm(_ ids: [String], command: BLECommand) {
        guard let wait = settings?.home.briturnBLEConfirmSeconds, let ble, !ids.isEmpty else { return }
        let before = Dictionary(ids.map { ($0, ble.state(for: $0)) }, uniquingKeysWith: { first, _ in first })
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            await self?.retryUnconfirmed(ids, command: command, before: before)
        }
    }

    private func retryUnconfirmed(_ ids: [String], command: BLECommand, before: [String: BriturnState?]) async {
        guard let client else { return }
        let unconfirmed = Set(ids.filter { id in
            guard let now = ble?.state(for: id) else { return true }
            switch command {
            case .power(let on): return now.on != on
            case .adjust: return now == (before[id] ?? nil)
            }
        })
        let devices = rows.filter { unconfirmed.contains($0.id) }.map(\.device)
        guard !devices.isEmpty else { return }
        do {
            let states: [String: BriturnState]
            switch command {
            case .power(let on): states = try await client.control(devices: devices, on: on)
            case .adjust(let change): states = try await cloudSend(change, client: client, devices: devices)
            }
            for (id, state) in states { apply(state, to: id) }
        } catch {
            handle(error)
        }
    }

    private func apply(_ state: BriturnState, to id: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].state = state
        rows[index].stateViaBLE = false
        rows[index].isOn = state.on
        rows[index].stale = false
        cloudReadings[id] = state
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
    /// cloud reading: the row has no state, already shows a Bluetooth one, or
    /// the cloud lists the light offline. Not within the readback hold-off of a
    /// command (an advert from before it can still be in flight).
    /// `cloudSilent`: the cloud just answered nothing for this light, so its
    /// older cloud reading is stale and the advert may replace it.
    private func applyBLE(_ state: BriturnState, to id: String, cloudSilent: Bool = false) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let row = rows[index]
        if let wrote = lastWriteAt[id], Date().timeIntervalSince(wrote) < readbackHoldOff { return }
        guard cloudSilent || row.state == nil || row.stateViaBLE || !row.device.online else { return }
        guard row.state != state || !row.stateViaBLE else { return }
        rows[index].state = state
        rows[index].stateViaBLE = true
        rows[index].isOn = state.on
        rows[index].stale = false
    }

    /// One look change over Bluetooth, as the desktop fans it out: colour then
    /// brightness, or white as one CCT packet (brightness inside it).
    private func sendOverBLE(_ change: BriturnAdjustment, to id: String) -> Bool {
        guard let ble = ble else { return false }
        switch change {
        case .brightness(let percent): return ble.send(id, brightness: percent)
        case .white(let cct, let brightness): return ble.send(id, brightness: brightness, white: true, cct: cct)
        case .colour(let rgb, let brightness): return ble.send(id, color: rgb, brightness: brightness)
        }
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
        guard let client = client, let settings = settings, busyID == nil, !targets.isEmpty else { return }
        busyID = busy
        markWritten(targets)
        defer { busyID = nil; markWritten(targets); persistCache() }
        let previousByID = Dictionary(targets.map { target in (target.id, rows.first { $0.id == target.id }?.isOn) },
                                      uniquingKeysWith: { first, _ in first })
        for target in targets { update(target.id, value) }
        // Lights in Bluetooth range are switched directly (no cloud round trip, like the desktop's
        // BLE-first route); the rest go to the cloud. A BLE send is not read back: the adverts
        // that follow correct the optimistic value.
        let viaBLE = targets.filter { ble?.send($0.id, on: value) == true }
        scheduleBLEConfirm(viaBLE.map(\.id), command: .power(value))
        let cloudTargets = targets.filter { target in !viaBLE.contains { $0.id == target.id } }
        guard !cloudTargets.isEmpty else { errorCode = nil; return }
        do {
            // control() sends, then re-reads once itself.
            let confirmed = try await client.control(devices: cloudTargets.map(\.device), on: value)
            for target in cloudTargets {
                if let state = confirmed[target.id] { apply(state, to: target.id) } else { update(target.id, value) }
            }
            errorCode = nil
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
                let states = try await client.queryStates(devices: targets.map(\.device))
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
    private func handle(_ error: Error) {
        // A cancelled view task is not a failure worth showing.
        if Task.isCancelled || error is CancellationError { return }
        errorCode = Self.code(error)
        if case BriturnCloudError.unauthorized = error {
            forgetLights()
            phase = .signedOut
        }
    }

    /// What the user reads: the client's plain-language description, not its code.
    static func code(_ error: Error) -> String {
        (error as? BriturnCloudError)?.errorDescription ?? error.localizedDescription
    }
}
