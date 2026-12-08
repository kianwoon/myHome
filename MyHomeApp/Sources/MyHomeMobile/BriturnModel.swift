import BriturnCloud
import Foundation

/// One Briturn light row. `isOn` is nil until the cloud has reported a state.
struct BriturnRow: Identifiable, Equatable {
    let device: BriturnCloudDevice
    var isOn: Bool?
    var id: String { device.canonicalID }
    /// Function name that marks a light as power-switchable (cloud-reported).
    static let powerFunction = "POWER"
    var canSwitch: Bool { device.supportsLighting && device.functions.contains(Self.powerFunction) }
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
        let known = Dictionary(rows.map { ($0.id, $0.isOn) }, uniquingKeysWith: { first, _ in first })
        rows = devices.map { BriturnRow(device: $0, isOn: known[$0.canonicalID] ?? nil) }
        do {
            let states = try await client.queryStates(devices: devices)
            rows = devices.map { BriturnRow(device: $0, isOn: states[$0.canonicalID]?.on) }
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

    /// Optimistic update, one send for all `targets`, then confirm.
    private func set(_ targets: [BriturnRow], to value: Bool, busy: String) async {
        guard let client = client, let settings = settings, busyID == nil, !targets.isEmpty else { return }
        busyID = busy
        defer { busyID = nil }
        let previousByID = Dictionary(targets.map { target in (target.id, rows.first { $0.id == target.id }?.isOn) },
                                      uniquingKeysWith: { first, _ in first })
        for target in targets { update(target.id, value) }
        do {
            // control() sends, then re-reads once itself.
            let confirmed = try await client.control(devices: targets.map(\.device), on: value)
            for target in targets { update(target.id, confirmed[target.id]?.on ?? value) }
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
                    if let read = states[target.id]?.on {
                        lastRead[target.id] = read
                        update(target.id, read)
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
