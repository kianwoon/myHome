import BriturnLAN
import Foundation
import TuyaBLE
import TuyaCloud
import TuyaLocal
import TuyaOpenAPI
import XCTest
@testable import NativeBackend
@testable import TuyaCloud

/// The app's real config section (Xcode/Info.plist, key NativeBackend.config),
/// so the tests run on the values the app ships and the plist is checked too.
enum BridgeConfigFixture {
    static var plistURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Xcode/Info.plist")
    }

    static func section() throws -> [String: Any] {
        let data = try Data(contentsOf: plistURL)
        let root = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        return try XCTUnwrap(root?["NativeBackend"] as? [String: Any])
    }

    static func load() throws -> NativeBridgeConfig {
        let raw = try XCTUnwrap(section()["config"] as? [String: Any])
        let data = try PropertyListSerialization.data(fromPropertyList: raw, format: .xml, options: 0)
        return try NativeBridgeConfig.decode(plist: data)
    }
}

/// A scripted App API account: canned results, a call log, no network.
final class FakeCloud: CloudAccount, @unchecked Sendable {
    struct Failure: Error {}
    private let lock = NSLock()
    private(set) var calls: [String] = []
    var deviceList: [TuyaDevice] = []
    var rooms: [String: String] = [:]
    var statusDPS: TuyaJSONObject? = TuyaJSONObject([("1", .bool(true))])
    var publishFails = false
    var online: [String: Bool] = [:]
    /// timerList answers in order; the last one repeats.
    var timerQueue: [[TuyaTimerEntry]] = []
    var specs: [String: TuyaProductSpec] = [:]
    var dpChange: TuyaDPChange?
    var failing = false
    /// The device list and online calls time out, the way a cloud that does not answer does.
    var unreachable = false
    var renameFails = false
    var timersFail = false
    var holdSeconds: Double = 0
    private var inFlight = 0
    private(set) var maxInFlight = 0
    private(set) var statusUpdates: [Bool] = []
    private(set) var updatedBodies: [TuyaTimerBody] = []
    private(set) var addedBodies: [TuyaTimerBody] = []
    var session: TuyaSessionState?
    private(set) var restored: [String] = []
    private(set) var published: [TuyaJSONObject] = []
    private(set) var renamed: [String] = []

    private func log(_ name: String) {
        lock.lock(); calls.append(name); lock.unlock()
    }

    func devices() async throws -> [TuyaDevice] {
        log("devices")
        if unreachable { throw TuyaCloudError(code: "TIMEOUT", number: TuyaErrorNumber.timeout) }
        if failing { throw Failure() }
        return deviceList
    }
    /// Whether `roomPlacements` says every room answered.
    var roomsComplete = true
    /// The account's rooms `moveDevice` can target.
    var roomList: [TuyaRoom] = [TuyaRoom(id: 70, name: "Kitchen")]
    var moveFails = false
    private(set) var moved: [String: Int] = [:]
    func roomPlacements() async throws -> TuyaRoomPlacements {
        log("roomPlacements"); return TuyaRoomPlacements(rooms: rooms, complete: roomsComplete)
    }
    func rooms() async throws -> [TuyaRoom] { log("rooms"); return roomList }
    func moveDevice(deviceId: String, toRoom roomId: Int) async throws {
        log("moveDevice")
        if moveFails { throw Failure() }
        lock.lock(); moved[deviceId] = roomId; lock.unlock()
    }
    func deviceStatus(deviceId: String) async throws -> TuyaJSONObject {
        log("deviceStatus")
        guard let dps = statusDPS else { throw Failure() }
        return dps
    }
    /// What `deviceSecKey` answers (nil = the record has none).
    var secKey: String?
    func deviceSecKey(deviceId: String) async throws -> String? {
        log("deviceSecKey")
        if failing { throw Failure() }
        return secKey
    }
    func publishDPS(deviceId: String, dps: TuyaJSONObject) async throws {
        log("publishDPS")
        if publishFails { throw Failure() }
        lock.lock(); published.append(dps); lock.unlock()
    }
    func renameDevice(deviceId: String, name: String) async throws {
        log("renameDevice")
        if renameFails { throw Failure() }
        lock.lock(); renamed.append(name); lock.unlock()
    }
    /// What the device list's last-report data says (`deviceReports`); empty by default.
    var reports: [String: TuyaCloudReport] = [:]
    /// The power data point asked for, per device id with a report.
    private(set) var reportPowerDpIds: [String: String] = [:]
    func deviceReports(powerDpId: @Sendable (String) -> String) async throws -> [String: TuyaCloudReport] {
        if failing { throw Failure() }
        for id in reports.keys { reportPowerDpIds[id] = powerDpId(id) }
        return reports
    }
    func deviceOnline() async throws -> [String: Bool] {
        log("deviceOnline")
        lock.lock(); inFlight += 1; maxInFlight = max(maxInFlight, inFlight); lock.unlock()
        defer { lock.lock(); inFlight -= 1; lock.unlock() }
        if holdSeconds > 0 { try? await Task.sleep(nanoseconds: UInt64(holdSeconds * 1_000_000_000)) }
        if unreachable { throw TuyaCloudError(code: "TIMEOUT", number: TuyaErrorNumber.timeout) }
        if failing { throw Failure() }
        return online
    }
    func productSpecs(productIds: [String]) async throws -> [String: TuyaProductSpec] {
        log("productSpecs"); return specs
    }
    func dpLastChange(deviceId: String, dpId: String, lookbackSeconds: Int, limit: Int) async throws -> TuyaDPChange {
        log("dpLastChange")
        guard let change = dpChange else { throw Failure() }
        return change
    }
    func timerList(deviceId: String, category: String?) async throws -> [TuyaTimerEntry] {
        log("timerList")
        if timersFail { throw Failure() }
        lock.lock(); defer { lock.unlock() }
        guard !timerQueue.isEmpty else { return [] }
        return timerQueue.count > 1 ? timerQueue.removeFirst() : timerQueue[0]
    }
    func timerAdd(deviceId: String, body: TuyaTimerBody) async throws -> String {
        log("timerAdd"); lock.lock(); addedBodies.append(body); lock.unlock(); return "group-1"
    }
    func timerUpdate(deviceId: String, groupId: String, category: String, body: TuyaTimerBody) async throws {
        log("timerUpdate"); lock.lock(); updatedBodies.append(body); lock.unlock()
    }
    func timerRemove(deviceId: String, category: String, groupId: String) async throws { log("timerRemove") }
    func timerStatusUpdate(deviceId: String, groupId: String, category: String, enabled: Bool) async throws {
        log("timerStatusUpdate"); lock.lock(); statusUpdates.append(enabled); lock.unlock()
    }
    func sendEmailCode() async throws { log("sendEmailCode") }
    func login(withCode code: String) async throws {
        log("login")
        session = TuyaSessionState(sid: "sid-new", at: "at-new", savedAt: 1_700_000_000)
    }
    func sessionState() async -> TuyaSessionState? { session }
    func restoreSession(sid: String, at: String?, savedAt: TimeInterval?) async -> Bool {
        lock.lock(); restored.append(sid); lock.unlock()
        return true
    }
}

final class FakeBriturn: BriturnControlling, @unchecked Sendable {
    var found: [BriturnDiscovered] = []
    var statusResult = BriturnStatus(on: true, rawPower: 0x23, mode: 0, w: 0, cool: 0, firmware: 1, r: 1, g: 2, b: 3)
    var timersResult = BriturnTimersResult(timers: [], format: .e0, readonly: false)
    private let lock = NSLock()
    private(set) var windows: [TimeInterval?] = []
    private(set) var setCalls: [String] = []

    func discover(window: TimeInterval?) async -> [BriturnDiscovered] {
        lock.lock(); windows.append(window); lock.unlock()
        return found
    }
    func state(ip: String) async throws -> BriturnStatus { statusResult }
    func set(ip: String, on: Bool?, rgb: (r: Int, g: Int, b: Int)?, cct: Double?, brightness: Double?,
             white: Int?) async throws -> BriturnSetResult {
        lock.lock(); setCalls.append(ip); lock.unlock()
        return BriturnSetResult(packets: 2, status: statusResult, statusError: nil)
    }
    func setGroup(members: [BriturnGroupMember], on: Bool?, rgb: (r: Int, g: Int, b: Int)?, cct: Double?,
                  brightness: Double?, white: Int?) async throws -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: members.map { ($0.id, true) })
    }
    func timers(ip: String) async throws -> BriturnTimersResult { timersResult }
    private(set) var replacedHandles: [[String]] = []
    func setTimers(ip: String, _ entries: [BriturnTimerEntry], replacing handles: [String]) async throws -> BriturnTimersResult {
        lock.withLock { replacedHandles.append(handles) }
        return timersResult
    }
    private(set) var timerChanges: [(id: String, handle: String, change: BriturnTimerChange)] = []
    var timerFailure: Error?
    func changeTimer(id: String, ip: String, handle: String, _ change: BriturnTimerChange) async throws -> String {
        if let timerFailure { throw timerFailure }
        lock.withLock { timerChanges.append((id, handle, change)) }
        return "cc"
    }
    func fanOut(members: [BriturnGroupMember],
                work: @escaping @Sendable (BriturnGroupMember) async -> Bool) async -> [String: Bool] {
        var out: [String: Bool] = [:]
        for member in members { out[member.id] = await work(member) }
        return out
    }
}

final class FakeScanner: TuyaScanning, @unchecked Sendable {
    var found: [TuyaDiscoveredDevice] = []
    private let lock = NSLock()
    private(set) var windows: [Double] = []

    func scan(config: TuyaDiscoveryConfig) async -> [TuyaDiscoveredDevice] {
        lock.lock(); windows.append(config.windowSeconds); lock.unlock()
        return found
    }
}

/// One bridge over a temp data directory with every outside call faked.
final class BridgeRig {
    let directory: URL
    let wire = FakeWire()
    let cloud = FakeCloud()
    /// The Tuya IoT Core wire; every test's requests land here, never on a real host.
    let iot = FakeIoT()
    let briturn = FakeBriturn()
    let scanner = FakeScanner()
    let arp = FakeARP([])
    let config: NativeBridgeConfig
    let bridge: NativeBridge
    private(set) var cloudFactoryCalls = 0

    init(_ test: XCTestCase, config override: ((inout NativeBridgeConfig) -> Void)? = nil,
         bluetooth: TuyaBluetoothRouting? = nil) throws {
        var config = try BridgeConfigFixture.load()
        override?(&config)
        self.config = config
        let directory = Fixture.tempDirectory(test)
        self.directory = directory
        let cloud = self.cloud
        let deps = NativeBridgeDependencies(
            makeDevice: wire.factory, arp: arp, sweeper: FakeSweeper(), briturn: briturn, scanner: scanner,
            cloud: { _, _ in cloud },
            openAPITransport: iot, openAPIClock: TuyaOpenAPISystemClock(),
            monotonicClock: TestClock().reader, now: { Date(timeIntervalSince1970: 1_700_000_000) },
            timeZone: { TimeZone(identifier: "UTC") ?? .current },
            environment: [config.backend.dataDirectory.overrideVariable: directory.path],
            tuyaBLE: bluetooth)
        bridge = NativeBridge(config: config, dependencies: deps)
    }

    var rosterURL: URL { directory.appendingPathComponent(config.backend.dataDirectory.rosterFileName) }
    var sessionURL: URL { directory.appendingPathComponent(config.bridge.sessionFileName) }
    var credentialsURL: URL { directory.appendingPathComponent(config.bridge.credentialsFileName) }

    func seedRoster(_ devices: [TuyaJSON]) throws {
        try DeviceRoster(directory: directory, fileName: config.backend.dataDirectory.rosterFileName)
            .update { $0 = devices }
    }

    /// Fake IoT Core project credentials (the make_cloud gate needs them for any cloud call).
    static let iotKeys: [String: Any] = ["apiKey": "key-1234", "apiSecret": "secret-abcdefgh", "apiRegion": "eu"]

    /// An App API account's tinytuya.json fields plus the fake IoT Core project credentials.
    static func account(_ extra: [String: Any] = [:]) -> [String: Any] {
        iotKeys.merging(["appApiEmail": "user@example.com"]) { $1 }.merging(extra) { $1 }
    }

    func writeCredentials(_ object: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: credentialsURL)
    }

    func writeSession(_ object: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: sessionURL)
    }

    /// One request, replies as the dynamic types callers get.
    func send(_ payload: [String: Any]) async throws -> [String: Any] {
        try await bridge.request(payload)
    }
}

/// One timer group as the cloud lists it (decoded, so no private init is needed).
func timerEntries(category: String = "myhomeapp", group: String = "g1", time: String = "07:30",
                  loops: String = "1111100", status: Int = 1, alias: String = "Wake",
                  code: String = "switch_1", value: Bool = true) throws -> [TuyaTimerEntry] {
    let json = """
    [{"category": {"category": "\(category)", "status": 1},
      "groups": [{"id": "\(group)", "timers": [{"time": "\(time)", "loops": "\(loops)", "status": \(status),
        "alias_name": "\(alias)", "functions": [{"code": "\(code)", "value": \(value)}]}]}]}]
    """
    return try JSONDecoder().decode([TuyaTimerEntry].self, from: Data(json.utf8))
}

extension XCTestCase {
    func assertKeys(_ reply: [String: Any], _ keys: [String], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(Set(reply.keys), Set(keys), file: file, line: line)
    }
}
