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
                await refresh()
            } else {
                phase = .signedOut
            }
        } catch {
            phase = .signedOut
            errorCode = Self.code(error)
        }
    }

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

    func set(_ row: BriturnRow, to value: Bool) async {
        guard let client = client, let settings = settings, busyID == nil else { return }
        busyID = row.id
        defer { busyID = nil }
        let previous = rows.first { $0.id == row.id }?.isOn
        update(row.id, value)
        do {
            // control() sends, then re-reads once itself.
            let confirmed = try await client.control(devices: [row.device], on: value)
            update(row.id, confirmed[row.id]?.on ?? value)
            errorCode = nil
        } catch BriturnCloudError.commandUnconfirmed {
            await confirm(row, value, previous: previous, client: client, settings: settings)
        } catch {
            handle(error)
            update(row.id, previous)
        }
    }

    /// The cloud state lags a command: re-read (never re-send) until it shows
    /// `value`, up to the configured attempts, then show the code.
    private func confirm(_ row: BriturnRow, _ value: Bool, previous: Bool?, client: BriturnCloudClient,
                         settings: AppSettings) async {
        var lastRead: Bool?
        for _ in 0..<settings.statusConfirmAttempts {
            do { try await Task.sleep(for: .seconds(settings.statusConfirmDelaySeconds)) } catch {
                update(row.id, lastRead ?? previous)
                return
            }
            do {
                let states = try await client.queryStates(devices: [row.device])
                if let read = states[row.id]?.on {
                    lastRead = read
                    update(row.id, read)
                    if read == value { errorCode = nil; return }
                }
            } catch {
                handle(error)
                update(row.id, lastRead ?? previous)
                return
            }
        }
        update(row.id, lastRead ?? previous)
        errorCode = BriturnCloudError.commandUnconfirmed.code
    }

    private func update(_ id: String, _ value: Bool?) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].isOn = value
    }

    /// A rejected session is dropped by the client; mirror that here.
    private func handle(_ error: Error) {
        errorCode = Self.code(error)
        if case BriturnCloudError.unauthorized = error {
            rows = []
            phase = .signedOut
        }
    }

    static func code(_ error: Error) -> String {
        (error as? BriturnCloudError)?.code ?? "UNKNOWN"
    }
}
