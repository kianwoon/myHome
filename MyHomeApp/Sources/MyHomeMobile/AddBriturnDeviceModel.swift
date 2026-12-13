import BriturnBLE
import BriturnCloud
import Foundation
import os

/// Drives the steps of adding a new Briturn light over Bluetooth. Each step runs only on its own tap,
/// can be aborted, and logs what it did (command ids, lengths, key names, numeric codes; never the
/// Wi-Fi name or password, the Briturn session or a cloud body).
@MainActor
final class AddBriturnDeviceModel: ObservableObject {
    enum Stage: Equatable { case check, scan, wifi, bluetoothOnly }

    /// How the last adding step ended.
    enum Result: Equatable {
        case none
        case added(viaWifi: Bool)
        case failed(stage: Stage, failure: BriturnAddFailure)
        case aborted
    }

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "briturnadd")

    let light: BLELight
    let advert: BLEAdvertInfo?
    let log: BriturnAddLog
    private let flow: BriturnAddFlow
    private let briturn: BriturnModel
    private var task: Task<Void, Never>?

    @Published private(set) var running: Stage?
    @Published private(set) var report: BriturnCheckReport?
    /// Strongest first; nil until a scan ran.
    @Published private(set) var networks: [BriturnWifiNetwork]?
    /// A code for a failed scan (no names).
    @Published private(set) var scanError: String?
    @Published private(set) var result: Result = .none
    /// The light turned up on the account after a failed step (a record was created): no further add is offered.
    @Published private(set) var onAccount = false

    init?(light: BLELight, briturn: BriturnModel) {
        guard let config = briturn.settings?.briturnAdd, let client = briturn.client, let route = briturn.ble else { return nil }
        self.light = light
        self.briturn = briturn
        let info = route.manager.advertInfo(for: light.id)
        advert = info
        let logger = Self.logger
        log = BriturnAddLog { line in logger.notice("MyHome: briturn-add \(line, privacy: .public)") }
        let known = Set(briturn.rows.compactMap { $0.device.macAddress.isEmpty ? nil : $0.device.macAddress })
        flow = BriturnAddFlow(transport: route.manager.provisionLink(for: light.id), cloud: client, config: config,
                              name: light.name, advert: info, knownMACs: known, log: log)
    }

    var isRunning: Bool { running != nil }
    var logText: String { log.text }
    var finished: Bool {
        if case .added = result { return true }
        return false
    }
    /// Step 3 needs Check to have found the light's Bluetooth-only net type.
    var canAddBluetoothOnly: Bool {
        guard let report else { return false }
        return report.supportsBluetoothOnly && !report.alreadyInHome && !finished && !onAccount
    }
    var canConnectWifi: Bool { !(report?.alreadyInHome ?? false) && !finished && !onAccount }
    /// Step 2 ended without the light on the account: Bluetooth only is the way on.
    var wifiFailed: Bool {
        if case .failed(.wifi, _) = result { return true }
        return false
    }

    // MARK: - Steps

    func check() {
        run(.check) { [self] in
            report = await flow.check()
            result = .none
        }
    }

    func scanWifi() {
        run(.scan) { [self] in
            do {
                networks = try await flow.scanWifi()
                scanError = nil
            } catch {
                guard !(error is CancellationError) else { return }
                scanError = BriturnAddFlow.errorCode(error)
            }
        }
    }

    /// Step 2. The caller clears its password field right after handing it over; it is not kept here.
    func connectWifi(ssid: String, password: String, bssid: String?) {
        run(.wifi) { [self] in
            result = await finish(.wifi, flow.connectWifi(ssid: ssid, password: password, bssid: bssid))
        }
    }

    /// Step 3.
    func addBluetoothOnly() {
        run(.bluetoothOnly) { [self] in
            result = await finish(.bluetoothOnly, flow.addBluetoothOnly())
        }
    }

    func abort() { task?.cancel() }

    private func finish(_ stage: Stage, _ outcome: BriturnAddOutcome) async -> Result {
        switch outcome {
        case .added(_, let viaWifi):
            await briturn.refresh()
            return .added(viaWifi: viaWifi)
        case .failed(let failure):
            // A cloud add may already have created the record (an offline light, or a refused poll after
            // an accepted one): refresh and look, so a second add is not offered on top of it.
            switch failure {
            case .notOnline, .cloud: await reconcileAfterCloudAttempt()
            default: break
            }
            return .failed(stage: stage, failure: failure)
        case .aborted: return .aborted
        }
    }

    /// Reloads the account's lights and records whether this light is now among them (the log also
    /// answers whether a Bluetooth-only record shows in the list at all).
    private func reconcileAfterCloudAttempt() async {
        await briturn.refresh()
        let mac = BriturnAddFlow.normalizedMAC(report?.netState?.mac ?? advert?.mac)
        let present = mac.map { mac in briturn.rows.contains { $0.device.macAddress == mac } } ?? false
        log.add("after the cloud attempt: account lights refreshed; this light's MAC is in the list = \(present)")
        if present { onAccount = true }
    }

    private func run(_ stage: Stage, _ work: @escaping @MainActor () async -> Void) {
        guard running == nil else { return }
        running = stage
        task = Task { [weak self] in
            await work()
            self?.running = nil
            self?.task = nil
        }
    }
}
