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
    private let config: TuyaBLERouterConfig
    /// Uuids of devices heard recently (or linked), so a tile the cloud calls offline can still
    /// switch over Bluetooth. Refreshed by `refreshNearby()` on the app's status poll.
    @Published private(set) var nearby: Set<String> = []
    /// When this phone last heard an advert from each device (by uuid), as of the last `refreshNearby`.
    /// Only adverts count (passive listening, no connection). The router is an actor, so views read
    /// this snapshot instead of asking it.
    @Published private(set) var lastHeard: [String: Date] = [:]
    /// Reads a device's Security V2 key from the cloud; set while Tuya is signed in.
    typealias SecKeySource = @Sendable (_ deviceID: String) async throws -> String?
    private var secKeySource: SecKeySource?
    /// Security keys loaded or fetched so far, by device id: a secret, never logged. Each is also
    /// kept in the Keychain (one item per device), so Bluetooth works after a relaunch offline.
    /// Each entry remembers the local key it belongs to: a device that was reset and added again
    /// gets new keys, and the old secKey must not be used with them (the device ignores the login).
    private var secKeys: [String: CachedSecKey] = [:]
    private struct CachedSecKey { let localKey: String; let secKey: String }
    private let store: SecretStore
    static let secKeyItemPrefix = "bleSecKey."
    /// The local key of a device added over Bluetooth, kept beside its secKey (same index).
    static let localKeyItemPrefix = "bleLocalKey."
    /// Keychain item listing the device ids that have a stored key, so sign-out can remove them
    /// all (the Keychain cannot be enumerated through `SecretStore`).
    static let secKeyIndexKey = "bleSecKeyIndex"
    /// Devices the cloud answered for without a usable key: not asked again this session.
    private var secKeyUnavailable: Set<String> = []
    private var foreground = false
    private var signedIn = false
    private var scanning = false
    /// Whether this route asked the router to pause status reads (so open/close pairs stay balanced).
    private var pausedForWifi = false

    /// Pauses (or resumes) background Bluetooth status reads of every device while a Connect to
    /// Wi-Fi sheet is open; scans, sends and writes are not affected.
    func pauseStatusReads(_ paused: Bool) {
        guard paused != pausedForWifi else { return }
        pausedForWifi = paused
        let router = self.router
        Task { await router.pauseStatusReads(paused) }
    }
    /// Start/stop calls run one after another, in the order they were asked for.
    private var queue: Task<Void, Never>?

    /// `router` defaults to the CoreBluetooth one: it creates no central (and asks for no
    /// permission) until the first `start()`.
    init(config: TuyaBLERouterConfig, store: SecretStore, router: TuyaBLERouter? = nil) {
        self.config = config
        self.store = store
        self.router = router ?? TuyaBLERouter.live(config: config)
    }

    /// A separate listen-only radio for the "Nearby Bluetooth devices" screen: it works signed out,
    /// reports every advert (so signal strength stays current) and never connects. The screen
    /// drops it when it closes, which stops its scan.
    func makeNearbyTransport(advertBufferLimit: Int? = nil) -> TuyaBLETransport {
        TuyaBLECentralTransport(disconnectTimeout: config.disconnectTimeoutSeconds, allowDuplicateAdverts: true,
                                advertBufferLimit: advertBufferLimit)
    }

    /// The radio the add-a-device screen connects through (one per screen, dropped with it).
    func makeActivationTransport() -> TuyaBLETransport {
        TuyaBLECentralTransport(disconnectTimeout: config.disconnectTimeoutSeconds)
    }

    /// Keychain storage for the keys a device added over Bluetooth is given.
    func makeActivationKeyStore() -> TuyaBLEActivationKeyStore {
        KeychainActivationKeyStore(store: store)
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

    /// Called when the cloud session appears (a source) or goes away (nil). Going away is also
    /// what a relaunch or an expired session looks like, so it only clears memory: the stored
    /// keys stay in the Keychain for offline Bluetooth. Only `forgetStoredSecKeys()` removes them.
    func setSecKeySource(_ source: SecKeySource?) {
        secKeySource = source
        if source == nil { secKeys = [:]; secKeyUnavailable = [] }
    }

    /// Explicit user sign-out: removes every stored key (the ids come from the index item).
    func forgetStoredSecKeys() {
        for id in storedDeviceIDs() {
            store.remove(Self.secKeyItemPrefix + id)
            store.remove(Self.localKeyItemPrefix + id)
        }
        store.remove(Self.secKeyIndexKey)
        secKeys = [:]
        secKeyUnavailable = []
    }

    private func storedDeviceIDs() -> [String] {
        guard let data = store.read(Self.secKeyIndexKey),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return ids
    }

    /// Stores a key that passed the length check and lists its device in the index.
    /// A stored secKey is used only with the local key it was stored beside; with none stored
    /// (kept by an older build) it cannot be checked and is used as before.
    private func storedLocalKeyMatches(_ device: TuyaDevice) -> Bool {
        guard let data = store.read(Self.localKeyItemPrefix + device.id),
              let stored = String(data: data, encoding: .utf8) else { return true }
        return stored == device.key
    }

    private func persist(_ key: String, localKey: String, for deviceID: String) {
        store.write(Data(key.utf8), for: Self.secKeyItemPrefix + deviceID)
        store.write(Data(localKey.utf8), for: Self.localKeyItemPrefix + deviceID)
        var ids = storedDeviceIDs()
        guard !ids.contains(deviceID) else { return }
        ids.append(deviceID)
        if let data = try? JSONEncoder().encode(ids) { store.write(data, for: Self.secKeyIndexKey) }
    }

    /// Re-reads which devices are in Bluetooth range; publishes only on a change. Nearby
    /// protocol 4 devices among `devices` get their security key fetched now, so it is ready
    /// before the first tap.
    func refreshNearby(devices: [TuyaDevice] = []) async {
        let current = scanning ? await router.nearbyUUIDs() : []
        if current != nearby { nearby = current }
        var heard = lastHeard
        for device in devices where !device.uuid.isEmpty {
            if scanning, let date = await router.lastHeard(uuid: device.uuid) { heard[device.uuid] = date }
        }
        if heard != lastHeard { lastHeard = heard }
        for device in devices where current.contains(device.uuid) && secKeys[device.id]?.localKey != device.key
            && !secKeyUnavailable.contains(device.id) {
            guard await router.advertisedProtocol(uuid: device.uuid) == TuyaBLEWire.protocolVersion4 else { continue }
            _ = await secKey(for: device)
        }
    }

    /// The security key: memory, then the Keychain, then the cloud (once). Only a key of exactly
    /// `secKeyLength` bytes is kept or stored; nil on any failure (the router then fails and the
    /// caller falls back). A cloud answer with no usable key is remembered; a thrown error is retried.
    private func secKey(for device: TuyaDevice) async -> String? {
        if let cached = secKeys[device.id] {
            if cached.localKey == device.key { return cached.secKey }
            secKeys[device.id] = nil
            secKeyUnavailable.remove(device.id)
        }
        if let data = store.read(Self.secKeyItemPrefix + device.id), let stored = String(data: data, encoding: .utf8),
           stored.utf8.count == TuyaBLECredentials.secKeyLength, storedLocalKeyMatches(device) {
            secKeys[device.id] = CachedSecKey(localKey: device.key, secKey: stored)
            return stored
        }
        guard !secKeyUnavailable.contains(device.id), let source = secKeySource else { return nil }
        let answer: String?
        do { answer = try await source(device.id) } catch { return nil }
        guard let fetched = answer, fetched.utf8.count == TuyaBLECredentials.secKeyLength else {
            secKeyUnavailable.insert(device.id)
            return nil
        }
        secKeys[device.id] = CachedSecKey(localKey: device.key, secKey: fetched)
        persist(fetched, localKey: device.key, for: device.id)
        return fetched
    }

    /// True when a command to this device would go over Bluetooth right now: listening, signed in,
    /// the device has a key and uuid, it is nearby, and (for protocol 4) its secKey is on hand.
    /// The caller shows this so a device the cloud calls offline but that is in range reads as
    /// controllable. Same gates as `set`, minus the dp mapping.
    func reachable(_ device: TuyaDevice) async -> Bool {
        guard scanning, !device.key.isEmpty, !device.uuid.isEmpty,
              await router.isNearby(uuid: device.uuid) else { return false }
        guard await router.advertisedProtocol(uuid: device.uuid) == TuyaBLEWire.protocolVersion4 else { return true }
        return await secKey(for: device) != nil
    }

    /// How one Bluetooth write ended.
    enum WriteResult: Equatable {
        /// The device itself reported the new value.
        case confirmed
        /// The frames went out but the device never confirmed (`TuyaBLEError.notConfirmed`): the change
        /// may have happened, so the caller must not show the asked-for value.
        case notConfirmed
        /// Bluetooth was tried and nothing is known to have changed.
        case failed
        /// Bluetooth was not tried (not listening, not nearby, no key, a dp the spec cannot type).
        case notAttempted
    }

    /// Writes one dp over Bluetooth and says how it ended; the caller falls back to the cloud on
    /// anything but `.confirmed`.
    func set(_ device: TuyaDevice, spec: TuyaProductSpec?, dpId: String, value: TuyaJSON) async -> WriteResult {
        guard scanning, !device.key.isEmpty, !device.uuid.isEmpty,
              let scalar = value.bleScalar,
              let dp = spec?.spec[dpId],
              let point = TuyaBLECloudDP.dataPoint(dpId: dpId, scalar: scalar, specType: dp.type,
                                                   enumRange: dp.enumOptions) else { return .notAttempted }
        guard await router.isNearby(uuid: device.uuid) else { return .notAttempted }
        let isV4 = await router.advertisedProtocol(uuid: device.uuid) == TuyaBLEWire.protocolVersion4
        let credentials = TuyaBLECredentials(deviceID: device.id, localKey: device.key, uuid: device.uuid,
                                             secKey: isV4 ? await secKey(for: device) : nil)
        do {
            _ = try await router.set(credentials: credentials, dps: [point])
            return .confirmed
        } catch TuyaBLEError.notConfirmed {
            return .notConfirmed
        } catch {
            return .failed
        }
    }
}

extension TuyaBLERoute {
    /// Reads the device's current values over Bluetooth, keyed by dp id the way the cloud keys
    /// them; only dps the spec can type are kept. Nil when nothing was read (not listening, not
    /// nearby, no key or spec, no status window configured, any Bluetooth failure).
    func status(_ device: TuyaDevice, spec: TuyaProductSpec?) async -> [String: TuyaJSON]? {
        guard scanning, !device.key.isEmpty, !device.uuid.isEmpty, let spec,
              await router.isNearby(uuid: device.uuid) else { return nil }
        let isV4 = await router.advertisedProtocol(uuid: device.uuid) == TuyaBLEWire.protocolVersion4
        let key = isV4 ? await secKey(for: device) : nil
        if isV4 && key == nil { return nil }
        let credentials = TuyaBLECredentials(deviceID: device.id, localKey: device.key, uuid: device.uuid, secKey: key)
        guard let points = try? await router.status(credentials: credentials) else { return nil }
        var values: [String: TuyaJSON] = [:]
        for point in points {
            let dpId = String(point.id)
            guard let dp = spec.spec[dpId],
                  let scalar = TuyaBLECloudDP.scalar(point.value, specType: dp.type, enumRange: dp.enumOptions)
            else { continue }
            values[dpId] = TuyaJSON(bleScalar: scalar)
        }
        return values
    }
}

extension TuyaJSON {
    init(bleScalar scalar: TuyaBLECloudScalar) {
        switch scalar {
        case .bool(let flag): self = .bool(flag)
        case .int(let number): self = .int(number)
        case .double(let number): self = .double(number)
        case .string(let text): self = .string(text)
        }
    }
}

/// Why a Bluetooth send could not even start (the radio, the device or its key was not ready).
enum TuyaBLERouteError: Error, Equatable {
    case unavailable
}

extension TuyaBLERoute {
    /// Sends the Wi-Fi network to a bound, nearby device over Bluetooth (same credentials path as
    /// `set`: local key, plus the secKey for protocol 4). The device's status byte (0 = done), nil
    /// when it did not answer. Throws `TuyaBLERouteError.unavailable` when nothing was attempted.
    /// The link is held `holdLinkSeconds` afterwards while the device joins. The network, its
    /// password and the cloud config are never logged or kept here.
    /// The join progress the device has reported since the last send (empty without a link).
    func wifiProgress(_ device: TuyaDevice) async -> [TuyaBLEWifiProgress] {
        guard !device.uuid.isEmpty else { return [] }
        return await router.wifiProgress(uuid: device.uuid)
    }

    /// The protocol 3 join results (command 34) the device has sent since the last send.
    func wifiJoinResults(_ device: TuyaDevice) async -> [UInt8] {
        guard !device.uuid.isEmpty else { return [] }
        return await router.wifiJoinResults(uuid: device.uuid)
    }

    func sendWifi(_ device: TuyaDevice, wifi: TuyaBLEWifiRequest, holdLinkSeconds: Double,
                  securityConfig: @escaping TuyaBLEWifiRegProvider) async throws -> UInt8? {
        guard scanning, !device.key.isEmpty, !device.uuid.isEmpty,
              await router.isNearby(uuid: device.uuid) else { throw TuyaBLERouteError.unavailable }
        let isV4 = await router.advertisedProtocol(uuid: device.uuid) == TuyaBLEWire.protocolVersion4
        let key = isV4 ? await secKey(for: device) : nil
        if isV4 && key == nil { throw TuyaBLERouteError.unavailable }
        let credentials = TuyaBLECredentials(deviceID: device.id, localKey: device.key, uuid: device.uuid, secKey: key)
        return try await router.sendWifi(credentials: credentials, wifi: wifi, holdLinkSeconds: holdLinkSeconds,
                                         securityConfig: securityConfig)
    }
}

extension TuyaBLERoute {
    /// Has a bound, nearby device scan for Wi-Fi networks and report them over Bluetooth (same
    /// credentials path as `sendWifi`). Throws `TuyaBLERouteError.unavailable` when nothing was
    /// attempted, `TuyaBLEError.wifiScanUnsupported` when the device cannot scan. Network names are
    /// returned for the screen and never logged.
    func scanWifi(_ device: TuyaDevice, count: Int, timeoutSeconds: Double) async throws -> [TuyaBLEWifiNetwork] {
        guard scanning, !device.key.isEmpty, !device.uuid.isEmpty,
              await router.isNearby(uuid: device.uuid) else { throw TuyaBLERouteError.unavailable }
        let isV4 = await router.advertisedProtocol(uuid: device.uuid) == TuyaBLEWire.protocolVersion4
        let key = isV4 ? await secKey(for: device) : nil
        if isV4 && key == nil { throw TuyaBLERouteError.unavailable }
        let credentials = TuyaBLECredentials(deviceID: device.id, localKey: device.key, uuid: device.uuid, secKey: key)
        return try await router.scanWifi(credentials: credentials, count: count, timeoutSeconds: timeoutSeconds)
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
