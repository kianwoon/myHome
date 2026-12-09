import Foundation
import TuyaBLE
import TuyaCloud

/// The Bluetooth side of Tuya devices: while the app is in front and Tuya is signed in, the
/// shared router listens for adverts, and a command to a nearby device can be written over
/// Bluetooth first. Anything that stops it (not in front, signed out, device not heard, no key
/// or uuid, a dp the spec cannot type, any Bluetooth failure) returns false, and the caller
/// uses the cloud exactly as before.
@MainActor
final class TuyaBLERoute: ObservableObject {
    private let router: TuyaBLERouter
    /// Uuids of devices heard recently (or linked), so a tile the cloud calls offline can still
    /// switch over Bluetooth. Refreshed by `refreshNearby()` on the app's status poll.
    @Published private(set) var nearby: Set<String> = []
    /// Reads a device's Security V2 key from the cloud; set while Tuya is signed in.
    typealias SecKeySource = @Sendable (_ deviceID: String) async throws -> String?
    private var secKeySource: SecKeySource?
    /// Security keys fetched so far, by device id. In memory only: a secret, never logged.
    private var secKeys: [String: String] = [:]
    /// Devices the cloud answered for without a usable key: not asked again this session.
    private var secKeyUnavailable: Set<String> = []
    private var foreground = false
    private var signedIn = false
    private var scanning = false
    /// Start/stop calls run one after another, in the order they were asked for.
    private var queue: Task<Void, Never>?

    /// `router` defaults to the CoreBluetooth one: it creates no central (and asks for no
    /// permission) until the first `start()`.
    init(config: TuyaBLERouterConfig, router: TuyaBLERouter? = nil) {
        self.router = router ?? TuyaBLERouter.live(config: config)
    }

    /// Called by the scene: Bluetooth scans only while the app is in front.
    func setForeground(_ active: Bool) {
        foreground = active
        applyScanning()
    }

    /// Called when Tuya connects or disconnects.
    func setSignedIn(_ connected: Bool) {
        signedIn = connected
        applyScanning()
    }

    /// Scans while in front and signed in (the first start raises the system's Bluetooth
    /// prompt); releases every link otherwise.
    private func applyScanning() {
        let wanted = foreground && signedIn
        guard wanted != scanning else { return }
        scanning = wanted
        let router = self.router
        let previous = queue
        queue = Task {
            await previous?.value
            if wanted { await router.start() } else { await router.stop() }
        }
    }

    /// Called when the cloud session appears (a source) or goes away (nil, which also forgets
    /// every key fetched with it).
    func setSecKeySource(_ source: SecKeySource?) {
        secKeySource = source
        if source == nil { secKeys = [:]; secKeyUnavailable = [] }
    }

    /// Re-reads which devices are in Bluetooth range; publishes only on a change. Nearby
    /// protocol 4 devices among `devices` get their security key fetched now, so it is ready
    /// before the first tap.
    func refreshNearby(devices: [TuyaDevice] = []) async {
        let current = scanning ? await router.nearbyUUIDs() : []
        if current != nearby { nearby = current }
        for device in devices where current.contains(device.uuid) && secKeys[device.id] == nil
            && !secKeyUnavailable.contains(device.id) {
            guard await router.advertisedProtocol(uuid: device.uuid) == TuyaBLEWire.protocolVersion4 else { continue }
            _ = await secKey(for: device)
        }
    }

    /// The cached security key, fetched once from the cloud when missing. Only a key of exactly
    /// `secKeyLength` bytes is kept; nil on any failure (the router then fails and the caller
    /// falls back). A cloud answer with no usable key is remembered; a thrown error is retried.
    private func secKey(for device: TuyaDevice) async -> String? {
        if let cached = secKeys[device.id] { return cached }
        guard !secKeyUnavailable.contains(device.id), let source = secKeySource else { return nil }
        let answer: String?
        do { answer = try await source(device.id) } catch { return nil }
        guard let fetched = answer, fetched.utf8.count == TuyaBLECredentials.secKeyLength else {
            secKeyUnavailable.insert(device.id)
            return nil
        }
        secKeys[device.id] = fetched
        return fetched
    }

    /// Writes one dp over Bluetooth. True only when the device itself reported the new value;
    /// false means nothing is known to have changed and the caller falls back.
    func set(_ device: TuyaDevice, spec: TuyaProductSpec?, dpId: String, value: TuyaJSON) async -> Bool {
        guard scanning, !device.key.isEmpty, !device.uuid.isEmpty,
              let scalar = value.bleScalar,
              let dp = spec?.spec[dpId],
              let point = TuyaBLECloudDP.dataPoint(dpId: dpId, scalar: scalar, specType: dp.type,
                                                   enumRange: dp.enumOptions) else { return false }
        guard await router.isNearby(uuid: device.uuid) else { return false }
        let isV4 = await router.advertisedProtocol(uuid: device.uuid) == TuyaBLEWire.protocolVersion4
        let credentials = TuyaBLECredentials(deviceID: device.id, localKey: device.key, uuid: device.uuid,
                                             secKey: isV4 ? await secKey(for: device) : nil)
        return (try? await router.set(credentials: credentials, dps: [point])) != nil
    }
}

extension TuyaJSON {
    /// The scalar the Bluetooth mapper understands; nil for null, arrays and objects.
    var bleScalar: TuyaBLECloudScalar? {
        switch self {
        case .bool(let flag): return .bool(flag)
        case .int(let number): return .int(number)
        case .double(let number): return .double(number)
        case .string(let text): return .string(text)
        default: return nil
        }
    }
}
