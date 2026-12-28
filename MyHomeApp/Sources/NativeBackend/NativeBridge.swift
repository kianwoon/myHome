import Foundation
import TuyaCloud
import TuyaLocal

/// The desktop's command surface (ported from the retired bridge.py dispatch
/// :3930): requests in, replies out. It is the app's only backend and owns
/// devices.json, the per-device locks and the App API session.
///
/// Every command holds one slot of a global cap (bridge.py _WORKER_SEM) for
/// its whole run. Requests and replies cross a JSONSerialization round trip, so
/// callers see the dynamic types the old Python bridge's JSON lines gave them.
public final class NativeBridge: @unchecked Sendable {
    let config: NativeBridgeConfig
    let texts: BridgeTexts
    let roster: DeviceRoster
    let credentialsFile: JSONFile
    let appAPI: AppAPISession
    let iot: IoTCore
    let exchange: LocalExchange
    let recovery: LANRecovery
    let deps: NativeBridgeDependencies
    /// Bluetooth Security V2 keys fetched from the cloud, by device id (memory only).
    let bluetoothSecKeys = BluetoothSecKeyCache()
    private let slots: AsyncSemaphore

    public init(config: NativeBridgeConfig, dependencies: NativeBridgeDependencies? = nil) {
        let deps = dependencies ?? NativeBridgeDependencies.live(config)
        let directory = DataDirectory.resolve(config.backend.dataDirectory, environment: deps.environment)
        let roster = DeviceRoster(directory: directory, fileName: config.backend.dataDirectory.rosterFileName)
        let credentialsFile = JSONFile(url: directory.appendingPathComponent(config.bridge.credentialsFileName),
                                       tempPrefix: "." + (config.bridge.credentialsFileName as NSString).deletingPathExtension + "-")
        let sessionFile = JSONFile(url: directory.appendingPathComponent(config.bridge.sessionFileName),
                                   tempPrefix: "." + (config.bridge.sessionFileName as NSString).deletingPathExtension + "-")
        let recovery = LANRecovery(config: config.backend.recovery, arp: deps.arp, sweeper: deps.sweeper,
                                   roster: roster, clock: deps.monotonicClock)
        self.config = config
        self.texts = config.texts
        self.deps = deps
        self.roster = roster
        self.credentialsFile = credentialsFile
        self.appAPI = AppAPISession(credentials: credentialsFile, session: sessionFile, config: config,
                                    factory: deps.cloud)
        self.iot = IoTCore(credentials: credentialsFile, config: config.openAPI,
                           transport: deps.openAPITransport, clock: deps.openAPIClock)
        self.recovery = recovery
        self.exchange = LocalExchange(
            config: config.backend, roster: roster, recovery: recovery,
            health: LocalHealth(config: config.backend.health, clock: deps.monotonicClock),
            makeDevice: deps.makeDevice, clock: deps.monotonicClock)
        self.slots = AsyncSemaphore(count: config.backend.exchange.maxConcurrentExchanges)
        // Listen for Tuya adverts from the start, so a device is already known to be nearby
        // when its first command arrives.
        if let bluetooth = deps.tuyaBLE { Task { await bluetooth.start() } }
    }

    /// Releases what the bridge holds open: the Bluetooth links and the advert scan.
    public func stop() {
        guard let bluetooth = deps.tuyaBLE else { return }
        Task { await bluetooth.stop() }
    }

    /// One command. A request that is not a JSON object gets the bridge's
    /// failure reply; nothing here throws for a device or cloud failure.
    public func request(_ payload: [String: Any]) async throws -> [String: Any] {
        guard let request = BridgeJSON.request(payload) else {
            return BridgeJSON.reply(Reply.failure(texts(.requestFailed)))
        }
        await slots.acquire()
        defer { slots.release() }
        return BridgeJSON.reply(await dispatch(request))
    }

    /// bridge.py dispatch. The commands the desktop never sends (briturnstatus,
    /// gh_*) are not part of this surface and answer "unknown command".
    func dispatch(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        switch request.string("cmd") ?? "" {
        case "ping": return Reply.ok()
        case "list": return handleList()
        case "status": return await withDeviceId(request) { await self.handleStatus($0) }
        case "set": return await withDeviceId(request) { await self.handleSet($0, dps: request["dps"], deadline: Self.setDeadline(request[Self.setDeadlineKey])) }
        case "rename": return await handleRename(request)
        case "setroom": return await handleSetRoom(request)
        case "rescan": return await handleRescan(request)
        case "cloudsync": return await handleCloudSync()
        case "cloudstatus": return await handleCloudStatus(request)
        case Self.nearbyCommand: return await handleNearby()
        case Self.bluetoothStatusCommand: return await withDeviceId(request) { await self.handleBluetoothStatus($0) }
        case "specs": return await handleSpecs(request)
        case "codemap": return await handleSpecs(request.setting("refresh", .bool(true)))
        case "schedules": return await handleSchedules(request)
        case "schedadd": return await handleSchedAdd(request)
        case "schededit": return await handleSchedEdit(request)
        case "scheddel": return await handleSchedDel(request)
        case "schedtoggle": return await handleSchedToggle(request)
        case "dplast": return await handleDPLast(request)
        case "config": return handleConfig()
        case "setconfig": return await handleSetConfig(request)
        case "appapi_signin": return await handleSignIn(request)
        case "briturnscan": return await handleBriturnScan(request)
        case "briturnset": return await handleBriturnSet(request)
        case "briturngroup": return handleBriturnGroup(request)
        case "briturnsetgroup": return await handleBriturnSetGroup(request)
        case "briturntimers": return await handleBriturnTimers(request)
        case "briturntimerchange": return await handleBriturnTimerChange(request)
        case "briturntimerset": return await handleBriturnTimerSet(request)
        case "briturntimersetgroup": return await handleBriturnTimerSetGroup(request)
        default: return Reply.failure(texts(.unknownCommand))
        }
    }

    /// status / set need a string `id` (bridge.py dispatch).
    private func withDeviceId(_ request: TuyaJSONObject,
                              _ handler: (String) async -> TuyaJSONObject) async -> TuyaJSONObject {
        guard let id = request.string("id") else { return Reply.failure(texts(.missingDeviceId)) }
        return await handler(id)
    }

    // MARK: - Shared helpers

    /// The roster records, fresh from disk; an unreadable roster is an empty one
    /// (bridge.py main: `_devices = []`).
    func entries() -> [RosterEntry] {
        (try? roster.devices()) ?? []
    }

    func entry(_ id: String?) -> RosterEntry? {
        guard let id = id else { return nil }
        return entries().first { $0.id == id }
    }
}
