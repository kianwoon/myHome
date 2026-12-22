import Foundation
import SwiftUI
import TuyaBLE
import TuyaCloud

/// Drives the three explicit stages of adding an unbound Tuya device over Bluetooth. Each stage
/// runs only on its own tap, can be aborted, and reports every step. Nothing advances by itself.
@MainActor
final class AddTuyaDeviceModel: ObservableObject {
    enum Stage: Equatable { case release, check, add, send }

    /// What the release stage reported, for the sheet's hint.
    enum ReleaseNotice: Equatable { case sent, refused(UInt8) }

    let device: TuyaBLENearbyDevice
    /// The latest advert heard from this device (the sheet's header follows it, so the bound bit can be
    /// watched flipping after a release).
    @Published private(set) var current: TuyaBLENearbyDevice
    @Published private(set) var releaseNotice: ReleaseNotice?
    private let context: HomeContext
    private let settings: TuyaBLEActivationSettings
    private let log = TuyaBLEActivationLog()
    private var activator: TuyaBLEActivator?
    private var task: Task<Void, Never>?
    /// The rooms known before this add. Adding a device again gives it a new cloud record in no
    /// room, under the same device id, so its old room is only known from here.
    private let roomsBefore: [String: String]

    @Published private(set) var running: Stage?
    /// Steps in the order they started, with their latest status.
    @Published private(set) var steps: [(step: TuyaBLEActivationStep, status: TuyaBLEActivationStatus)] = []
    @Published private(set) var checkLines: [String] = []
    @Published private(set) var canAdd = false
    @Published private(set) var canSend = false
    /// The cloud holds a record that may still be removed.
    @Published private(set) var hasRecord = false
    /// The key delivery failed in a way that leaves it unknown whether the device holds the keys.
    @Published private(set) var ambiguous = false
    @Published private(set) var delivered = false
    @Published private(set) var finished = false
    @Published private(set) var message: String?

    init?(device: TuyaBLENearbyDevice, context: HomeContext) {
        guard let settings = context.settings?.tuyaBLEActivation, device.deviceUUID != nil,
              context.session.service != nil, context.tuyaBLE != nil else { return nil }
        self.device = device
        self.current = device
        self.context = context
        self.settings = settings
        roomsBefore = context.tuya?.rooms ?? [:]
    }

    /// Follows the nearby scan: keeps the latest advert of this device.
    func update(_ devices: [TuyaBLENearbyDevice]) {
        guard let latest = devices.first(where: { $0.peripheralID == device.peripheralID }), latest != current else { return }
        current = latest
    }

    /// The advert still says the device holds a binding: a release is recommended before Check.
    var releaseRecommended: Bool { (current.advertBoundBit ?? current.bound) == true }

    var logText: String { log.text }
    var isRunning: Bool { running != nil }
    /// Closing now would leave something behind (a running stage, or a record the user did not remove).
    var needsCareOnClose: Bool { isRunning || hasRecord }
    /// After a failure that may have reached the device, or after the keys were acknowledged, the last
    /// stage only verifies.
    var sendIsRetryVerify: Bool { ambiguous || delivered }

    // MARK: - Stages

    func start(_ stage: Stage) {
        guard running == nil else { return }
        running = stage
        message = nil
        releaseNotice = nil
        steps = []
        task = Task { [weak self] in await self?.perform(stage) }
    }

    func abort() {
        task?.cancel()
        guard let activator else { return }
        Task { await activator.abort() }
    }

    /// Removes the cloud record (only when the activator allows it) and says what happened.
    func removeRecord() {
        guard running == nil, let activator else { return }
        running = .add
        Task { [weak self] in
            let outcome = await activator.removeRecord()
            await self?.finishRemoval(outcome)
        }
    }

    /// Cleans up on close: stops what runs and removes a record that no key was sent for.
    func close() async {
        task?.cancel()
        if let activator {
            await activator.abort()
            if await activator.hasRemovableRecord { await activator.removeRecord() }
        }
    }

    private func finishRemoval(_ outcome: String) async {
        message = outcome
        await syncFlags()
        running = nil
    }

    private func perform(_ stage: Stage) async {
        defer { running = nil; task = nil }
        do {
            let activator = try await ensureActivator()
            switch stage {
            case .release:
                let outcome = try await activator.release()
                // A released device must be checked again before anything is added.
                checkLines = []
                canAdd = false
                if case .refused(let status) = outcome {
                    releaseNotice = .refused(status)
                } else {
                    releaseNotice = .sent
                }
            case .check:
                let check = try await activator.check()
                checkLines = check.summaryLines
                canAdd = check.canAdd
                message = check.canAdd ? nil : check.refusal?.rawValue
            case .add:
                try await activator.addToHome()
                canSend = true
                canAdd = false
            case .send:
                try await activator.sendKeys()
                finished = true
                if let devID = await activator.devID { await restoreRoom(devID: devID) }
                await context.tuya?.refresh()
            }
        } catch {
            message = log.scrub(String(describing: error))
        }
        await syncFlags()
    }

    /// Puts a device that was in a room before it was reset back into that room. The device is
    /// already added by now, so a failure is only logged: it then shows under "Other", and its
    /// page can still move it.
    private func restoreRoom(devID: String) async {
        guard let name = roomsBefore[devID], let service = context.session.service else { return }
        do {
            guard let room = try await service.rooms().first(where: { $0.name == name }) else {
                log.add("room: the earlier room no longer exists")
                return
            }
            try await service.moveDevice(deviceId: devID, toRoom: room.id)
            log.add("room: put back in its earlier room")
        } catch {
            log.add("room: not put back, \(ErrorText.code(error))")
        }
    }

    private func syncFlags() async {
        guard let activator else { return }
        hasRecord = await activator.hasRemovableRecord
        ambiguous = await activator.keysAmbiguous
        delivered = await activator.keysDelivered
        if !hasRecord && !delivered && !ambiguous && !finished { canSend = false }
        if await activator.recordRemoved {
            // A removed record ends this attempt: the next check starts a fresh one.
            self.activator = nil
            canAdd = false
            canSend = false
        }
    }

    private func ensureActivator() async throws -> TuyaBLEActivator {
        if let activator { return activator }
        guard let service = context.session.service, let route = context.tuyaBLE, let uuid = device.deviceUUID else {
            throw TuyaBLEError.invalidCredentials
        }
        let homes = try await service.activationHomes()
        guard let home = homes.first else { throw TuyaCloudError.noHome }
        let target = TuyaBLEActivationTarget(peripheralID: device.peripheralID, uuid: uuid,
                                             securityV2Supported: device.securityV2Supported,
                                             securityV2Enabled: device.securityV2Enabled,
                                             productIDRaw: device.productIDRaw)
        log.add("home chosen: first of \(homes.count)")
        let made = TuyaBLEActivator(
            target: target, homeID: home.id,
            cloud: TuyaActivationAdapter(service: service, api: settings.api),
            keyStore: route.makeActivationKeyStore(), transport: route.makeActivationTransport(),
            config: settings.ble, log: log,
            onEvent: { [weak self] event in DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply(event) } } })
        activator = made
        return made
    }

    private func apply(_ event: TuyaBLEActivationEvent) {
        if let index = steps.firstIndex(where: { $0.step == event.step }) {
            steps[index].status = event.status
        } else {
            steps.append((event.step, event.status))
        }
    }
}

extension TuyaCloudError {
    /// "No home on the account": a code only.
    static let noHome = TuyaCloudError(code: "NO_HOME")
}
