import Foundation
import OSLog
import TuyaBLE
import TuyaCloud

/// "Connect to Wi-Fi" for a Bluetooth-bound Tuya device (docs/tuya-ble-activation.md section 11):
/// env (and, for a PSK device, security config) from the cloud, the network sent over Bluetooth,
/// then the cloud polled until the device reports Wi-Fi. The Wi-Fi name and password exist only as
/// arguments of `start`: they are never stored, logged or put in defaults.
@MainActor
final class WifiConnectModel: ObservableObject {
    /// Same category as the Bluetooth lines, so one log query shows the whole attempt.
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? String(describing: WifiConnectModel.self),
                                    category: "tuyable")
    enum Phase: Equatable {
        case idle
        /// Cloud lookups and the Bluetooth write.
        case sending
        /// Sent; waiting for the cloud to show the device online.
        case waiting
        case connected
        /// Timed out. `status` is the device's reply byte (nil = it did not reply).
        case notConnected(status: UInt8?)
        /// Nothing (or not everything) could be sent; `code` is an error code, never user data.
        case failed(code: String)
    }

    /// "Scan nearby Wi-Fi": the device listens for networks and reports them over Bluetooth.
    enum ScanPhase: Equatable {
        case idle
        case scanning
        /// Strongest first; may be empty ("No networks reported").
        case results([TuyaBLEWifiNetwork])
        /// The device's firmware does not announce the scan.
        case unsupported
        case failed(code: String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var scan: ScanPhase = .idle
    /// The device's own latest join report (stage and status, as it sent them) during and after
    /// the wait; nil until it reports. Shown raw: what the numbers mean is not documented.
    @Published private(set) var progress: TuyaBLEWifiProgress?
    /// The latest protocol 3 join result (command 34 type byte) the device sent; nil until it does.
    @Published private(set) var joinResult: UInt8?

    private let device: TuyaDevice
    private let service: CloudService
    private let bluetooth: TuyaBLERoute
    let settings: WifiConnectSettings
    private let onSessionExpired: () -> Void
    private let onFinished: () async -> Void
    private var task: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?

    init(device: TuyaDevice, service: CloudService, bluetooth: TuyaBLERoute, settings: WifiConnectSettings,
         onSessionExpired: @escaping () -> Void, onFinished: @escaping () async -> Void) {
        self.device = device
        self.service = service
        self.bluetooth = bluetooth
        self.settings = settings
        self.onSessionExpired = onSessionExpired
        self.onFinished = onFinished
    }

    var isBusy: Bool { phase == .sending || phase == .waiting }

    /// Starts one attempt (ignored while one runs). The caller clears its password field afterwards.
    func start(ssid: String, password: String) {
        guard !isBusy, !isScanning else {
            Self.log.notice("wifi send tapped but ignored: an attempt or scan is running")
            return
        }
        // Never the name or password: only whether a password was typed.
        Self.log.notice("wifi send tapped, password given \(!password.isEmpty, privacy: .public)")
        phase = .sending
        progress = nil
        joinResult = nil
        task = Task { [weak self] in await self?.run(ssid: ssid, password: password) }
    }

    var isScanning: Bool { scan == .scanning }

    /// Asks the device for the networks it hears (ignored while a scan or a send runs). The names
    /// exist only in `scan` for the screen: they are never logged or stored.
    func scanNearby() {
        guard !isScanning, !isBusy else { return }
        scan = .scanning
        scanTask = Task { [weak self] in await self?.runScan() }
    }

    /// Stops waiting (the sheet closed). Anything already sent to the device stays sent.
    /// The sheet is showing: the device's background status reads stop until `cancel`.
    func open() {
        bluetooth.pauseStatusReads(true)
    }

    func cancel() {
        bluetooth.pauseStatusReads(false)
        task?.cancel()
        task = nil
        scanTask?.cancel()
        scanTask = nil
        if isBusy { phase = .idle }
        if isScanning { scan = .idle }
    }

    private func runScan() async {
        do {
            let (bluetooth, device, settings) = (self.bluetooth, self.device, self.settings)
            let found = try await retryingConnect("wifi scan") {
                try await bluetooth.scanWifi(device, count: settings.scanCount, timeoutSeconds: settings.scanTimeoutSeconds)
            }
            guard !Task.isCancelled else { return }
            // Strongest first; a network without a signal reading goes last.
            scan = .results(found.enumerated().sorted { lhs, rhs in
                let (a, b) = (lhs.element.rssi ?? Int.min, rhs.element.rssi ?? Int.min)
                return a != b ? a > b : lhs.offset < rhs.offset
            }.map(\.element))
        } catch {
            guard !Task.isCancelled else { return }
            if case TuyaBLEError.wifiScanUnsupported = error { scan = .unsupported } else { scan = .failed(code: Self.code(error)) }
        }
    }

    private func run(ssid: String, password: String) async {
        var status: UInt8?
        do {
            let service = self.service
            let secket = try await service.wifiEnvSecket()
            // Inferred, not confirmed against the app: see `TuyaCloudClient.wifiRegion`.
            let region = await service.wifiRegion()
            let wifi = TuyaBLEWifiRequest(ssid: ssid, password: password, env: secket, region: region)
            let (bluetooth, device, settings) = (self.bluetooth, self.device, self.settings)
            status = try await retryingConnect("wifi send") {
                try await bluetooth.sendWifi(device, wifi: wifi, holdLinkSeconds: settings.timeoutSeconds) { level in
                    try await service.securityConfig(level: level).compactString()
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            // A Bluetooth timeout can strike after the data went out (the reply wait is inside the
            // same budget), so it is "maybe sent": poll the cloud with no status instead of failing.
            guard case TuyaBLEError.timeout = error else {
                if ErrorText.isSession(error) { onSessionExpired() }
                phase = .failed(code: Self.code(error))
                Self.log.notice("wifi send failed before the wait: \(Self.code(error), privacy: .public)")
                return
            }
            status = nil
        }
        guard !Task.isCancelled else { return }
        phase = .waiting
        for _ in 0..<settings.pollAttempts {
            do { try await Task.sleep(for: .seconds(settings.pollIntervalSeconds)) } catch { return }
            await readJoinReports()
            // A failed or unknown read is just "not yet". A device whose record has no Wi-Fi flag
            // shows it joined by being listed online.
            let flagged = (try? await service.wifiEnabled(deviceId: device.id)) == true
            let listedOnline = flagged ? true : (try? await service.deviceOnline())?[device.id] == true
            if listedOnline {
                phase = .connected
                Self.log.notice("wifi send ended: connected")
                await onFinished()
                return
            }
        }
        await readJoinReports()
        phase = .notConnected(status: status)
        Self.log.notice("wifi send ended: not connected, device status \(status.map(String.init) ?? "none", privacy: .public), join result \(self.joinResult.map(String.init) ?? "none", privacy: .public)")
        await onFinished()
    }

    /// The device's own reports over the held link: protocol 4 progress and protocol 3 results.
    private func readJoinReports() async {
        if let latest = await bluetooth.wifiProgress(device).last { progress = latest }
        if let latest = await bluetooth.wifiJoinResults(device).last { joinResult = latest }
    }

    /// Runs `operation`, trying again (up to `settings.connectTries` in all) while it fails because
    /// the Bluetooth connection itself timed out or failed: then nothing reached the device, so a
    /// retry cannot send twice. Any other error, or the last one, is thrown.
    private func retryingConnect<T>(_ label: String, _ operation: () async throws -> T) async throws -> T {
        var tried = 1
        while true {
            do { return try await operation() } catch {
                let beforeSending: Bool
                switch error {
                case TuyaBLEError.timeout(let stage): beforeSending = stage == "connection"
                case TuyaBLEError.connectFailed: beforeSending = true
                default: beforeSending = false
                }
                guard beforeSending, tried < settings.connectTries, !Task.isCancelled else { throw error }
                Self.log.notice("\(label, privacy: .public): connection failed (try \(tried, privacy: .public) of \(self.settings.connectTries, privacy: .public)), trying again")
                tried += 1
            }
        }
    }

    /// A short code for the screen: the cloud's code, or the Bluetooth failure's case name.
    private static func code(_ error: Error) -> String {
        if error is TuyaCloudError { return ErrorText.code(error) }
        if error is TuyaBLERouteError { return "BLE_UNAVAILABLE" }
        if let ble = error as? TuyaBLEError {
            if case .payloadTooLarge = ble { return "BLE_PAYLOAD_TOO_LARGE" }
            if case .timeout = ble { return "BLE_TIMEOUT" }
            // The case itself (e.g. busy, disconnected, connectFailed("link")): Bluetooth errors
            // carry stage names and codes only, never keys, and a bare "BLE_ERROR" hid which one.
            return "BLE_ERROR: \(String(describing: ble))"
        }
        return "UNKNOWN"
    }
}
