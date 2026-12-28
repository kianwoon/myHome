import BriturnLAN
import Foundation
import TuyaBLE
import TuyaCloud
import TuyaLocal
import TuyaOpenAPI

/// What the bridge needs of the Bluetooth router; `TuyaBLERouter` conforms, tests substitute a fake.
public protocol TuyaBluetoothRouting: Sendable {
    /// Begins listening for adverts.
    func start() async
    func stop() async
    func isNearby(uuid: String) async -> Bool
    /// Every device uuid `isNearby` holds true for right now (empty while stopped).
    func nearbyUUIDs() async -> Set<String>
    /// The Bluetooth protocol (3 or 4) in the device's last advert; nil when none was heard.
    func advertisedProtocol(uuid: String) async -> UInt8?
    /// Writes the data points and returns once the device itself reported them; throws otherwise.
    func set(credentials: TuyaBLECredentials, dps: [TuyaBLEDataPoint]) async throws -> [TuyaBLEDataPoint]
    /// When the device's last advert was heard, whatever the heard window; nil when none was.
    func lastHeard(uuid: String) async -> Date?
    /// Asks the device for its data points over Bluetooth (the router's status window applies).
    func status(credentials: TuyaBLECredentials) async throws -> [TuyaBLEDataPoint]
}

extension TuyaBLERouter: TuyaBluetoothRouting {}

/// The Tuya App API calls the bridge commands use. `TuyaCloudClient` conforms;
/// tests substitute a fake, so no command test ever reaches the cloud.
public protocol CloudAccount: Sendable {
    func devices() async throws -> [TuyaDevice]
    func roomPlacements() async throws -> TuyaRoomPlacements
    func rooms() async throws -> [TuyaRoom]
    func moveDevice(deviceId: String, toRoom roomId: Int) async throws
    func deviceStatus(deviceId: String) async throws -> TuyaJSONObject
    /// The Bluetooth Security V2 key of a device (a secret); nil when the cloud record has none.
    func deviceSecKey(deviceId: String) async throws -> String?
    func publishDPS(deviceId: String, dps: TuyaJSONObject) async throws
    func renameDevice(deviceId: String, name: String) async throws
    func deviceOnline() async throws -> [String: Bool]
    /// Each device's last data report and kept power value, from the App API device list.
    /// `powerDpId` names the power data point of a device id.
    func deviceReports(powerDpId: @Sendable (String) -> String) async throws -> [String: TuyaCloudReport]
    func productSpecs(productIds: [String]) async throws -> [String: TuyaProductSpec]
    func dpLastChange(deviceId: String, dpId: String, lookbackSeconds: Int, limit: Int) async throws -> TuyaDPChange
    func timerList(deviceId: String, category: String?) async throws -> [TuyaTimerEntry]
    func timerAdd(deviceId: String, body: TuyaTimerBody) async throws -> String
    func timerUpdate(deviceId: String, groupId: String, category: String, body: TuyaTimerBody) async throws
    func timerRemove(deviceId: String, category: String, groupId: String) async throws
    func timerStatusUpdate(deviceId: String, groupId: String, category: String, enabled: Bool) async throws
    func sendEmailCode() async throws
    func login(withCode code: String) async throws
    func sessionState() async -> TuyaSessionState?
    /// Adopts a persisted session so a restart does not need a new emailed code.
    func restoreSession(sid: String, at: String?, savedAt: TimeInterval?) async -> Bool
}

extension CloudAccount {
    /// An account with no report data (a test double) answers none.
    public func deviceReports(powerDpId: @Sendable (String) -> String) async throws -> [String: TuyaCloudReport] { [:] }
}

extension TuyaCloudClient: CloudAccount {
    public func timerUpdate(deviceId: String, groupId: String, category: String, body: TuyaTimerBody) async throws {
        _ = try await timerUpdate(deviceId: deviceId, groupId: groupId, category: category, body: body) as TuyaJSON
    }

    public func timerRemove(deviceId: String, category: String, groupId: String) async throws {
        _ = try await timerRemove(deviceId: deviceId, category: category, groupId: groupId) as TuyaJSON
    }

    public func timerStatusUpdate(deviceId: String, groupId: String, category: String, enabled: Bool) async throws {
        _ = try await timerStatusUpdate(deviceId: deviceId, groupId: groupId, category: category,
                                        enabled: enabled) as TuyaJSON
    }
}

/// Builds the App API client for one account; production wraps `TuyaCloudClient`.
public typealias CloudAccountFactory = @Sendable (TuyaCloudConfig, TuyaCloudCredentials) throws -> CloudAccount

/// The Briturn LAN calls the bridge commands use. The live adapter wraps
/// `BriturnLANClient`; tests substitute a fake, so no command test opens a socket.
public protocol BriturnControlling: Sendable {
    /// Broadcast discovery for `window` seconds (the configured window when nil).
    func discover(window: TimeInterval?) async -> [BriturnDiscovered]
    func state(ip: String) async throws -> BriturnStatus
    func set(ip: String, on: Bool?, rgb: (r: Int, g: Int, b: Int)?, cct: Double?, brightness: Double?,
             white: Int?) async throws -> BriturnSetResult
    func setGroup(members: [BriturnGroupMember], on: Bool?, rgb: (r: Int, g: Int, b: Int)?, cct: Double?,
                  brightness: Double?, white: Int?) async throws -> [String: Bool]
    func timers(ip: String) async throws -> BriturnTimersResult
    /// Refused when the light no longer holds the timers `handles` were read from.
    func setTimers(ip: String, _ entries: [BriturnTimerEntry], replacing handles: [String]) async throws -> BriturnTimersResult
    /// Returns the timer's new handle.
    func changeTimer(id: String, ip: String, handle: String, _ change: BriturnTimerChange) async throws -> String
    /// Runs `work` over the members the way a group set does (chunked, concurrent).
    func fanOut(members: [BriturnGroupMember], work: @escaping @Sendable (BriturnGroupMember) async -> Bool) async -> [String: Bool]
}

/// Production Briturn control over real sockets.
public struct LiveBriturn: BriturnControlling {
    private let config: BriturnLANConfig
    private let client: BriturnLANClient

    public init(config: BriturnLANConfig) {
        self.config = config
        self.client = BriturnLANClient(config: config)
    }

    public func discover(window: TimeInterval?) async -> [BriturnDiscovered] {
        guard let window = window else { return await client.discover() }
        var scoped = config
        scoped.discoveryWindow = window
        return await BriturnLANClient(config: scoped).discover()
    }

    public func state(ip: String) async throws -> BriturnStatus { try await client.state(ip: ip) }

    public func set(ip: String, on: Bool?, rgb: (r: Int, g: Int, b: Int)?, cct: Double?, brightness: Double?,
                    white: Int?) async throws -> BriturnSetResult {
        try await client.set(ip: ip, on: on, rgb: rgb, cct: cct, brightness: brightness, white: white)
    }

    public func setGroup(members: [BriturnGroupMember], on: Bool?, rgb: (r: Int, g: Int, b: Int)?, cct: Double?,
                         brightness: Double?, white: Int?) async throws -> [String: Bool] {
        try await client.setGroup(members: members, on: on, rgb: rgb, cct: cct, brightness: brightness, white: white)
    }

    public func timers(ip: String) async throws -> BriturnTimersResult { try await client.timers(ip: ip) }

    public func setTimers(ip: String, _ entries: [BriturnTimerEntry],
                          replacing handles: [String]) async throws -> BriturnTimersResult {
        try await client.setTimers(ip: ip, entries, replacing: handles)
    }

    public func changeTimer(id: String, ip: String, handle: String, _ change: BriturnTimerChange) async throws -> String {
        try await client.changeTimer(id: id, ip: ip, handle: handle, change)
    }

    public func fanOut(members: [BriturnGroupMember],
                       work: @escaping @Sendable (BriturnGroupMember) async -> Bool) async -> [String: Bool] {
        await client.fanOut(members: members, retryFailed: false, work: work)
    }
}

/// One discovery scan of the Tuya broadcast ports.
public protocol TuyaScanning: Sendable {
    func scan(config: TuyaDiscoveryConfig) async -> [TuyaDiscoveredDevice]
}

public struct LiveTuyaScanner: TuyaScanning {
    public init() {}

    public func scan(config: TuyaDiscoveryConfig) async -> [TuyaDiscoveredDevice] {
        await TuyaDiscovery.scan(config: config, listener: TuyaPOSIXUDPListener(), prober: TuyaProbeSender())
    }
}

/// Everything the bridge reaches outside itself, so tests can replace each one.
public struct NativeBridgeDependencies: Sendable {
    public var makeDevice: LocalDeviceFactory
    public var arp: ARPReading
    public var sweeper: SubnetSweeping
    public var briturn: BriturnControlling
    public var scanner: TuyaScanning
    public var cloud: CloudAccountFactory
    /// The HTTP path of Tuya IoT Core; required so a test never reaches Tuya by default.
    public var openAPITransport: TuyaOpenAPITransport
    public var openAPIClock: TuyaOpenAPIClock
    public var monotonicClock: @Sendable () -> TimeInterval
    public var now: @Sendable () -> Date
    public var timeZone: @Sendable () -> TimeZone
    public var environment: [String: String]
    /// The Bluetooth router tried before the local and cloud paths; nil = Bluetooth is not used.
    public var tuyaBLE: TuyaBluetoothRouting?

    public init(makeDevice: @escaping LocalDeviceFactory, arp: ARPReading, sweeper: SubnetSweeping,
                briturn: BriturnControlling, scanner: TuyaScanning, cloud: @escaping CloudAccountFactory,
                openAPITransport: TuyaOpenAPITransport, openAPIClock: TuyaOpenAPIClock,
                monotonicClock: @escaping @Sendable () -> TimeInterval, now: @escaping @Sendable () -> Date,
                timeZone: @escaping @Sendable () -> TimeZone, environment: [String: String],
                tuyaBLE: TuyaBluetoothRouting? = nil) {
        self.tuyaBLE = tuyaBLE
        self.makeDevice = makeDevice
        self.arp = arp
        self.sweeper = sweeper
        self.briturn = briturn
        self.scanner = scanner
        self.cloud = cloud
        self.openAPITransport = openAPITransport
        self.openAPIClock = openAPIClock
        self.monotonicClock = monotonicClock
        self.now = now
        self.timeZone = timeZone
        self.environment = environment
    }

    /// Real sockets, processes and cloud.
    public static func live(_ config: NativeBridgeConfig,
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> NativeBridgeDependencies {
        let runner = ProcessCommandRunner(launcher: config.backend.recovery.commandLauncher)
        let recovery = config.backend.recovery
        return NativeBridgeDependencies(
            makeDevice: LocalExchange.liveFactory(config: config.backend.local),
            arp: CommandARPReader(runner: runner, command: recovery.arpCommand,
                                  timeoutSeconds: recovery.commandTimeoutSeconds),
            sweeper: UDPSubnetSweeper(config: recovery, runner: runner),
            briturn: LiveBriturn(config: config.briturn),
            scanner: LiveTuyaScanner(),
            cloud: { cloudConfig, credentials in try TuyaCloudClient(config: cloudConfig, credentials: credentials) },
            openAPITransport: TuyaOpenAPIURLSessionTransport(),
            openAPIClock: TuyaOpenAPISystemClock(),
            monotonicClock: LocalExchange.monotonicClock,
            now: { Date() },
            timeZone: { TimeZone.current },
            environment: environment,
            tuyaBLE: config.backend.tuyaBLE.map { TuyaBLERouter.live(config: $0) })
    }
}
