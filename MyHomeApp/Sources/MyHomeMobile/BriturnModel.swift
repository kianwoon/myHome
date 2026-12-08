import BriturnCloud
import Foundation

/// One Briturn light row. `isOn` is nil until the cloud has reported a state.
struct BriturnRow: Identifiable, Equatable {
    let device: BriturnCloudDevice
    var isOn: Bool?
    /// Last state read from the cloud; nil until one arrives.
    var state: BriturnState?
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

    @Published private(set) var phase: Phase = .restoring
    @Published private(set) var rows: [BriturnRow] = []
    @Published private(set) var errorCode: String?
    @Published private(set) var loading = false
    @Published private(set) var busyID: String?
    @Published private(set) var signingIn = false

    let defaultRegion: BriturnCloudRegion?
    private let client: BriturnCloudClient?
    private let settings: AppSettings?
    private var initialRefresh: Task<Void, Never>?

    init(configResult: Result<BriturnCloudConfig, AppConfig.Failure>, settings: AppSettings?) {
        self.settings = settings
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
                phase = .signedOut
            }
        } catch {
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
            phase = .signedIn(maskedEmail: account.maskedEmail)
            await refresh()
        } catch {
            errorCode = Self.code(error)
        }
    }

    func signOut() async {
        do { try await client?.signOut() } catch { errorCode = Self.code(error); return }
        rows = []
        errorCode = nil
        phase = .signedOut
    }

    // MARK: - Devices

    /// Reloads lights and their states. A failure keeps the last good rows.
    func refresh() async {
        guard case .signedIn = phase, let client = client else { return }
        loading = true
        defer { loading = false }
        let devices: [BriturnCloudDevice]
        do {
            devices = try await client.syncDevices()
        } catch {
            handle(error)
            return
        }
        // Publish the list first so a failed state read still shows the lights.
        let known = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rows = devices.map { BriturnRow(device: $0, isOn: known[$0.canonicalID]?.isOn, state: known[$0.canonicalID]?.state) }
        await readStates(client: client)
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
    private func readStates(client: BriturnCloudClient) async {
        let startedAt = Date()
        do {
            let devices = rows.map(\.device)
            let states = try await client.queryStates(devices: devices)
            let now = Date()
            for device in devices where device.supportsLighting {
                let id = device.canonicalID
                if let wrote = lastWriteAt[id], wrote > startedAt || now.timeIntervalSince(wrote) < readbackHoldOff {
                    continue
                }
                if let state = states[id] { apply(state, to: id) } else { update(id, nil) }
            }
            errorCode = nil
        } catch {
            handle(error)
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
        defer { busyID = nil; markWritten(capable) }
        do {
            let states: [String: BriturnState]
            let devices = capable.map(\.device)
            switch change {
            case .brightness(let percent):
                states = try await client.control(devices: devices, brightness: percent)
            case .white(let cct, let brightness):
                states = try await client.control(devices: devices, brightness: brightness, white: true, cct: cct)
            case .colour(let rgb, let brightness):
                states = try await client.control(devices: devices, color: rgb, brightness: brightness)
            }
            for (id, state) in states { apply(state, to: id) }
            errorCode = nil
            return true
        } catch {
            handle(error)
            return false
        }
    }

    private func apply(_ state: BriturnState, to id: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].state = state
        rows[index].isOn = state.on
    }

    /// Optimistic update, one send for all `targets`, then confirm.
    private func set(_ targets: [BriturnRow], to value: Bool, busy: String) async {
        guard let client = client, let settings = settings, busyID == nil, !targets.isEmpty else { return }
        busyID = busy
        markWritten(targets)
        defer { busyID = nil; markWritten(targets) }
        let previousByID = Dictionary(targets.map { target in (target.id, rows.first { $0.id == target.id }?.isOn) },
                                      uniquingKeysWith: { first, _ in first })
        for target in targets { update(target.id, value) }
        do {
            // control() sends, then re-reads once itself.
            let confirmed = try await client.control(devices: targets.map(\.device), on: value)
            for target in targets {
                if let state = confirmed[target.id] { apply(state, to: target.id) } else { update(target.id, value) }
            }
            errorCode = nil
        } catch BriturnCloudError.commandUnconfirmed {
            await confirm(targets, value, previous: previousByID, client: client, settings: settings)
        } catch {
            handle(error)
            for target in targets { update(target.id, previousByID[target.id] ?? nil) }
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
    }

    /// A rejected session is dropped by the client; mirror that here.
    private func handle(_ error: Error) {
        // A cancelled view task is not a failure worth showing.
        if Task.isCancelled || error is CancellationError { return }
        errorCode = Self.code(error)
        if case BriturnCloudError.unauthorized = error {
            rows = []
            phase = .signedOut
        }
    }

    /// What the user reads: the client's plain-language description, not its code.
    static func code(_ error: Error) -> String {
        (error as? BriturnCloudError)?.errorDescription ?? error.localizedDescription
    }
}
