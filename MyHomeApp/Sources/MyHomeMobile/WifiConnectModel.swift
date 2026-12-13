import Foundation
import TuyaBLE
import TuyaCloud

/// "Connect to Wi-Fi" for a Bluetooth-bound Tuya device (docs/tuya-ble-activation.md section 11):
/// env (and, for a PSK device, security config) from the cloud, the network sent over Bluetooth,
/// then the cloud polled until the device reports Wi-Fi. The Wi-Fi name and password exist only as
/// arguments of `start`: they are never stored, logged or put in defaults.
@MainActor
final class WifiConnectModel: ObservableObject {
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

    @Published private(set) var phase: Phase = .idle

    private let device: TuyaDevice
    private let service: CloudService
    private let bluetooth: TuyaBLERoute
    private let settings: WifiConnectSettings
    private let onSessionExpired: () -> Void
    private let onFinished: () async -> Void
    private var task: Task<Void, Never>?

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
        guard !isBusy else { return }
        phase = .sending
        task = Task { [weak self] in await self?.run(ssid: ssid, password: password) }
    }

    /// Stops waiting (the sheet closed). Anything already sent to the device stays sent.
    func cancel() {
        task?.cancel()
        task = nil
        if isBusy { phase = .idle }
    }

    private func run(ssid: String, password: String) async {
        var status: UInt8?
        do {
            let service = self.service
            let secket = try await service.wifiEnvSecket()
            // Inferred, not confirmed against the app: see `TuyaCloudClient.wifiRegion`.
            let region = await service.wifiRegion()
            let wifi = TuyaBLEWifiRequest(ssid: ssid, password: password, env: secket, region: region)
            status = try await bluetooth.sendWifi(device, wifi: wifi, holdLinkSeconds: settings.timeoutSeconds) { level in
                try await service.securityConfig(level: level).compactString()
            }
        } catch {
            guard !Task.isCancelled else { return }
            // A Bluetooth timeout can strike after the data went out (the reply wait is inside the
            // same budget), so it is "maybe sent": poll the cloud with no status instead of failing.
            guard case TuyaBLEError.timeout = error else {
                if ErrorText.isSession(error) { onSessionExpired() }
                phase = .failed(code: Self.code(error))
                return
            }
            status = nil
        }
        guard !Task.isCancelled else { return }
        phase = .waiting
        for _ in 0..<settings.pollAttempts {
            do { try await Task.sleep(for: .seconds(settings.pollIntervalSeconds)) } catch { return }
            // A failed or unknown read is just "not yet".
            if (try? await service.wifiEnabled(deviceId: device.id)) == true {
                phase = .connected
                await onFinished()
                return
            }
        }
        phase = .notConnected(status: status)
        await onFinished()
    }

    /// A short code for the screen: the cloud's code, or the Bluetooth failure's case name.
    private static func code(_ error: Error) -> String {
        if error is TuyaCloudError { return ErrorText.code(error) }
        if error is TuyaBLERouteError { return "BLE_UNAVAILABLE" }
        if let ble = error as? TuyaBLEError {
            if case .payloadTooLarge = ble { return "BLE_PAYLOAD_TOO_LARGE" }
            if case .timeout = ble { return "BLE_TIMEOUT" }
            return "BLE_ERROR"
        }
        return "UNKNOWN"
    }
}
