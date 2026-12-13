import BriturnCloud
import XCTest
@testable import BriturnBLE

/// A scripted light: each command id maps to the replies it gives in turn (the last one repeats).
final class FakeLight: BriturnProvisionTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [UInt8: [[UInt8]?]]
    private(set) var sent: [(command: UInt8, payload: [UInt8], version: UInt8)] = []
    private(set) var timeouts: [TimeInterval] = []
    private(set) var connects = 0
    private(set) var disconnects = 0
    var connectFails = false
    /// Replies are given only for this header version (nil: any).
    var answersOnlyVersion: UInt8?

    init(_ script: [UInt8: [[UInt8]?]]) { self.script = script }

    func connect(timeout: TimeInterval) async throws {
        lock.lock(); defer { lock.unlock() }
        connects += 1
        if connectFails { throw BriturnProvisionError.connect("test") }
    }

    func request(command: UInt8, payload: [UInt8], version: UInt8, expectReply: Bool,
                 timeout: TimeInterval) async throws -> [UInt8]? {
        lock.lock()
        sent.append((command, payload, version))
        timeouts.append(timeout)
        var reply: [UInt8]?
        var answers = answersOnlyVersion.map { $0 == version } ?? true
        if var queue = script[command], !queue.isEmpty {
            reply = queue.count > 1 ? queue.removeFirst() : queue[0]
            script[command] = queue.isEmpty ? [reply] : queue
        } else { answers = false }
        lock.unlock()
        guard expectReply else { return nil }
        guard answers, let reply else { throw BriturnProvisionError.timeout(command: command) }
        return reply
    }

    func disconnect() async { lock.lock(); disconnects += 1; lock.unlock() }
    func commands() -> [UInt8] { lock.lock(); defer { lock.unlock() }; return sent.map(\.command) }
}

final class FakeCloud: BriturnAddCloud, @unchecked Sendable {
    private let lock = NSLock()
    var bind: Result<BriturnBindState, Error> = .success(.unbound)
    var servers = BriturnAddServers(values: ["server": "192.0.2.5,8080", "serverOld": "192.0.2.6,9090"])
    var wifiAdds: [Result<BriturnAddResult, Error>] = [.success(BriturnAddResult(online: true, deviceID: 11, keys: ["online"]))]
    var bleAdd: Result<BriturnAddResult, Error> = .success(BriturnAddResult(online: nil, deviceID: 12, keys: ["deviceId"]))
    private(set) var calls: [String] = []
    private(set) var wifiBodies: [BriturnAddFields] = []
    private(set) var bleBodies: [(BriturnAddFields, String)] = []

    private func note(_ name: String) { lock.lock(); calls.append(name); lock.unlock() }
    func firstHomeID() async throws -> Int { note("home"); return 7 }
    func bindState(entityType: String, uuid: String?, mac: String) async throws -> BriturnBindState {
        note("bind"); return try bind.get()
    }
    func wifiServers() async throws -> BriturnAddServers { note("server"); return servers }
    func addWifiLight(_ fields: BriturnAddFields) async throws -> BriturnAddResult {
        note("wifiAdd")
        lock.lock(); wifiBodies.append(fields)
        let next = wifiAdds.count > 1 ? wifiAdds.removeFirst() : wifiAdds[0]
        lock.unlock()
        return try next.get()
    }
    func addBluetoothLight(_ fields: BriturnAddFields, encryptType: String) async throws -> BriturnAddResult {
        note("bleAdd"); lock.lock(); bleBodies.append((fields, encryptType)); lock.unlock()
        return try bleAdd.get()
    }
}

final class BriturnAddFlowTests: XCTestCase {
    private let config = BriturnAddConfig(
        connectTimeoutSeconds: 1, replyTimeoutSeconds: 1, scanMaxNetworks: 2, disconnectSettleSeconds: 0,
        joinPollIntervalSeconds: 0.001, joinPollAttempts: 3, joinSuccessStates: [4, 6], serverKey: "server", serverApp: nil,
        netStatePollIntervalSeconds: 0.001, netStatePollAttempts: 3, cloudPollIntervalSeconds: 0.001, cloudPollAttempts: 3,
        protocol2Manufacturers: [0x5A57], wifiBleManufacturers: [0x5A4C])

    private func advert(manufacturer: UInt8 = 0x4C, bleVersion: UInt8 = 7) -> BLEAdvertInfo {
        var blob: [UInt8] = [0x00, 0x5A, manufacturer, bleVersion, 0xAA, 0xBB, 0xCC, 0x00, 0x11, 0x22, 0x00, 0x5F, 0x0A, 0x02]
        blob += [UInt8](repeating: 0, count: 16)
        return BLEAdvertInfo.parse(Data(blob))!
    }

    private func json(_ text: String) -> [UInt8] { Array(text.utf8) }
    private let netStateReply = #"{"code":0,"payload":{"MAC":"AA:BB:CC:00:11:22","MID":"M1","lver":3,"time":12,"aesVer":1,"iconFlage":2,"LANcode":0,"WANcode":0,"uuid":"u1","mskey":"SECRET"}}"#
    private func light(extra: [UInt8: [[UInt8]?]] = [:]) -> FakeLight {
        var script: [UInt8: [[UInt8]?]] = [
            30: [[0x00, 0x01, 0x00, 0x01, 0x01]],
            31: [json(#"{"code":0,"payload":["01","03","04","05","07","09"]}"#)],
            7: [json(netStateReply)],
            3: [json(#"{"code":0,"payload":{"state":4}}"#)],
            1: [json(#"{"code":0,"payload":[{"s":"A","r":-70},{"s":"B","r":-50},{"s":"C","r":-90}]}"#)],
            9: [json(#"{"code":0}"#)]]
        for (key, value) in extra { script[key] = value }
        return FakeLight(script)
    }

    private func flow(_ light: FakeLight, cloud: FakeCloud = FakeCloud(), advert: BLEAdvertInfo? = nil,
                      known: Set<String> = [], log: BriturnAddLog = BriturnAddLog()) -> BriturnAddFlow {
        BriturnAddFlow(transport: light, cloud: cloud, config: config, name: "LEDnetWF-test",
                       advert: advert ?? self.advert(), knownMACs: known, log: log)
    }

    // MARK: step 1

    func testCheckReadsTheLightAndAsksTheCloudWithoutChangingAnything() async {
        let light = light(), cloud = FakeCloud()
        let report = await flow(light, cloud: cloud).check()
        XCTAssertEqual(light.commands(), [30, 31, 7])
        XCTAssertEqual(cloud.calls, ["bind"])
        XCTAssertEqual(report.supportedCommands, [1, 3, 4, 5, 7, 9])
        XCTAssertTrue(report.supportsBluetoothOnly)
        XCTAssertEqual(report.netState?.mac, "AA:BB:CC:00:11:22")
        XCTAssertEqual(report.attributeTypes, [1])
        XCTAssertEqual(report.bindState, .unbound)
        XCTAssertTrue(report.lightAnswered)
        XCTAssertFalse(report.alreadyInHome)
        XCTAssertEqual(light.disconnects, 1)
    }

    func testWrongHeaderIsOnlyProbedBrieflyThenTheAnsweringHeaderGetsTheFullTimeout() async throws {
        let light = light()
        light.answersOnlyVersion = 1
        let probing = BriturnAddConfig(
            connectTimeoutSeconds: 1, replyTimeoutSeconds: 15, scanMaxNetworks: 2, disconnectSettleSeconds: 0,
            joinPollIntervalSeconds: 0.001, joinPollAttempts: 3, joinSuccessStates: [4, 6], serverKey: "server", serverApp: nil,
            netStatePollIntervalSeconds: 0.001, netStatePollAttempts: 3, cloudPollIntervalSeconds: 0.001, cloudPollAttempts: 3,
            protocol2Manufacturers: [0x5A57], wifiBleManufacturers: [0x5A4C], headerProbeSeconds: 4)
        let flow = BriturnAddFlow(transport: light, cloud: FakeCloud(), config: probing, name: "LEDnetWF-test",
                                  advert: advert(bleVersion: 7), knownMACs: [], log: BriturnAddLog())
        let networks = try await flow.scanWifi()
        XCTAssertFalse(networks.isEmpty)
        // The advert's version picks header 0, the light answers only header 1: header 0 is probed
        // for 4 s, then header 1 gets the full 15 s.
        XCTAssertEqual(light.sent.map(\.version), [0, 1])
        XCTAssertEqual(light.timeouts, [4, 15])
    }

    func testWifiAddStopsBeforeChangingALightOnTooLong() async {
        let light = light()                                      // netStateReply: "time":12
        let strict = BriturnAddConfig(
            connectTimeoutSeconds: 1, replyTimeoutSeconds: 1, scanMaxNetworks: 2, disconnectSettleSeconds: 0,
            joinPollIntervalSeconds: 0.001, joinPollAttempts: 3, joinSuccessStates: [4, 6], serverKey: "server", serverApp: nil,
            netStatePollIntervalSeconds: 0.001, netStatePollAttempts: 3, cloudPollIntervalSeconds: 0.001, cloudPollAttempts: 3,
            protocol2Manufacturers: [0x5A57], wifiBleManufacturers: [0x5A4C], maxPoweredSeconds: 10)
        let cloud = FakeCloud()
        let flow = BriturnAddFlow(transport: light, cloud: cloud, config: strict, name: "LEDnetWF-test",
                                  advert: advert(), knownMACs: [], log: BriturnAddLog())
        let outcome = await flow.connectWifi(ssid: "net", password: "pw")
        XCTAssertEqual(outcome, .failed(.needsPowerCycle(seconds: 12)))
        // Nothing written: no disconnect (2), credentials (4) or server (5), no cloud add.
        XCTAssertTrue(Set(light.commands()).isDisjoint(with: [2, 4, 5]))
        XCTAssertFalse(cloud.calls.contains("wifiAdd"))
    }

    func testBluetoothOnlyModeFollowsTheManufacturerNotTheCmd31List() async {
        // Live AK001: cmd 31 listed neither 9 nor 28, yet Briturn offers Bluetooth local mode by manufacturer.
        let light = light(extra: [31: [json(#"{"code":0,"payload":["01","03"]}"#)]])
        let report = await flow(light).check()                       // 0x5A4C: a Wi-Fi + BLE manufacturer
        XCTAssertTrue(report.supportsBluetoothOnly)
        let other = await flow(self.light(), advert: advert(manufacturer: 0x40)).check()
        XCTAssertFalse(other.supportsBluetoothOnly)                     // 0x5A40: on neither list
    }

    func testCheckFlagsALightAlreadyOnTheAccount() async {
        let report = await flow(light(), known: ["aabbcc001122"]).check()
        XCTAssertTrue(report.alreadyInHome)
    }

    func testCheckRetriesWithTheOtherHeaderWhenTheFirstGetsNoAnswer() async {
        let light = light()
        light.answersOnlyVersion = 1                 // a bleVersion 7 advert wrongly says header 0
        let report = await flow(light).check()
        XCTAssertEqual(report.answeredHeaderVersion, 1)
        XCTAssertTrue(report.supportsBluetoothOnly)
        XCTAssertEqual(light.commands().prefix(2), [30, 30])
    }

    func testCheckStillAsksTheCloudWhenTheLightDoesNotAnswer() async {
        let light = light()
        light.connectFails = true
        let cloud = FakeCloud()
        let report = await flow(light, cloud: cloud).check()
        XCTAssertFalse(report.lightAnswered)
        XCTAssertEqual(cloud.calls, ["bind"])
    }

    func testCheckLogHasNoMeshKeysAndNoCredentials() async {
        let log = BriturnAddLog()
        _ = await flow(light(), log: log).check()
        XCTAssertFalse(log.text.contains("SECRET"))
        XCTAssertTrue(log.text.contains("cmd 31"))
        XCTAssertTrue(log.text.contains("mskey"))   // the key name only
    }

    // MARK: scan

    func testScanListsTheStrongestFirstUpToTheConfiguredCount() async throws {
        let networks = try await flow(light()).scanWifi()
        XCTAssertEqual(networks.map(\.ssid), ["B", "A"])
    }

    // MARK: step 2

    func testWifiStepRunsTheDocumentedOrderThenPollsTheCloudUntilOnline() async {
        let light = light(extra: [3: [json(#"{"code":0,"payload":{"state":2}}"#), json(#"{"code":0,"payload":{"state":6}}"#)]])
        let cloud = FakeCloud()
        cloud.wifiAdds = [.failure(BriturnCloudError.server(5)),
                          .success(BriturnAddResult(online: false, deviceID: nil, keys: [])),
                          .success(BriturnAddResult(online: true, deviceID: 11, keys: ["online"]))]
        let log = BriturnAddLog()
        let outcome = await flow(light, cloud: cloud, log: log).connectWifi(ssid: "HomeNet", password: "hunter2")
        XCTAssertEqual(outcome, .added(deviceID: 11, viaWifi: true))
        // 30, 31, 7 (info), 2, 4, 3, 3 (state 2 then 6), 5, 7 (net state poll)
        XCTAssertEqual(light.commands(), [30, 31, 7, 2, 4, 3, 3, 5, 7])
        XCTAssertEqual(cloud.calls, ["home", "server", "wifiAdd", "wifiAdd", "wifiAdd"])
        XCTAssertEqual(light.sent.first { $0.command == 5 }.map { String(decoding: $0.payload, as: UTF8.self) }?.contains("192.0.2.5"), true)
        XCTAssertEqual(cloud.wifiBodies.first?.productID, 95)
        XCTAssertEqual(cloud.wifiBodies.first?.mac, "AA:BB:CC:00:11:22")
        XCTAssertEqual(cloud.wifiBodies.first?.uuid, "u1")
        XCTAssertFalse(log.text.contains("hunter2"))
        XCTAssertFalse(log.text.contains("HomeNet"))
        XCTAssertGreaterThanOrEqual(light.disconnects, 1)
    }

    func testWeakWifiEndsInARouterJoinFailureNotAHang() async {
        let light = light(extra: [3: [json(#"{"code":0,"payload":{"state":2}}"#)]])
        let cloud = FakeCloud()
        let outcome = await flow(light, cloud: cloud).connectWifi(ssid: "Far", password: "x")
        XCTAssertEqual(outcome, .failed(.routerJoin(lastState: 2)))
        XCTAssertEqual(light.commands().filter { $0 == 3 }.count, config.joinPollAttempts)
        XCTAssertFalse(light.commands().contains(5))      // the server is never pushed
        XCTAssertEqual(cloud.calls, ["home"])             // the home was resolved up front; nothing was added
    }

    func testBluetoothOnlyStaysAvailableAfterAFailedWifiStep() async {
        let light = light(extra: [3: [json(#"{"code":0,"payload":{"state":2}}"#)]])
        let cloud = FakeCloud()
        let sut = flow(light, cloud: cloud)
        let failed = await sut.connectWifi(ssid: "Far", password: "x")
        XCTAssertEqual(failed, .failed(.routerJoin(lastState: 2)))
        let connectsBefore = light.connects
        let outcome = await sut.addBluetoothOnly()
        XCTAssertEqual(outcome, .added(deviceID: 12, viaWifi: false))
        XCTAssertEqual(light.connects, connectsBefore + 1)   // it reconnected on its own
    }

    func testMissingServerKeyIsReportedAndNothingIsPushed() async {
        let cloud = FakeCloud()
        cloud.servers = BriturnAddServers(values: ["serverOld": "192.0.2.6,9090"])
        let light = light()
        let outcome = await flow(light, cloud: cloud).connectWifi(ssid: "Net", password: "x")
        XCTAssertEqual(outcome, .failed(.serverUnavailable("key-missing")))
        XCTAssertFalse(light.commands().contains(5))
    }

    func testCloudThatNeverShowsTheLightOnlineIsNotOnline() async {
        let cloud = FakeCloud()
        cloud.wifiAdds = [.success(BriturnAddResult(online: false, deviceID: 3, keys: []))]
        let outcome = await flow(light(), cloud: cloud).connectWifi(ssid: "Net", password: "x")
        XCTAssertEqual(outcome, .failed(.notOnline))
        XCTAssertEqual(cloud.calls.filter { $0 == "wifiAdd" }.count, config.cloudPollAttempts)
    }

    func testCloudRefusingEveryPollSurfacesItsCode() async {
        let cloud = FakeCloud()
        cloud.wifiAdds = [.failure(BriturnCloudError.server(5021))]
        let outcome = await flow(light(), cloud: cloud).connectWifi(ssid: "Net", password: "x")
        XCTAssertEqual(outcome, .failed(.cloud("SERVER_5021")))
    }

    func testAlreadyOnTheAccountIsRefusedBeforeAnythingIsSent() async {
        let light = light()
        let outcome = await flow(light, known: ["aabbcc001122"]).connectWifi(ssid: "Net", password: "x")
        XCTAssertEqual(outcome, .failed(.lightAlreadyInHome))
        XCTAssertFalse(light.commands().contains(4))
    }

    // MARK: step 3

    func testBluetoothOnlySendsCmd9ThenTheBleAddWithEncryptType() async {
        let light = light(), cloud = FakeCloud()
        let outcome = await flow(light, cloud: cloud).addBluetoothOnly()
        XCTAssertEqual(outcome, .added(deviceID: 12, viaWifi: false))
        XCTAssertEqual(light.commands().suffix(1), [9])
        XCTAssertEqual(cloud.bleBodies.first?.1, "TYPE_1")           // 0x5A4C is a Wi-Fi + Bluetooth light
        XCTAssertEqual(cloud.bleBodies.first?.0.extra["moduleId"] as? String, "M1")
        XCTAssertEqual(cloud.calls, ["home", "bleAdd"])
    }

    func testProtocol2ManufacturerUsesCmd28WithOneRawByte() async {
        let light = light(), cloud = FakeCloud()
        let outcome = await flow(light, cloud: cloud, advert: advert(manufacturer: 0x57)).addBluetoothOnly()
        XCTAssertEqual(outcome, .added(deviceID: 12, viaWifi: false))
        XCTAssertEqual(light.sent.last?.command, 28)
        XCTAssertEqual(light.sent.last?.payload, [0x02])
        XCTAssertEqual(cloud.bleBodies.first?.1, "TYPE_2")
    }

    func testLightRefusingNetTypeStopsBeforeTheCloud() async {
        let light = light(extra: [9: [json(#"{"code":3}"#)]]), cloud = FakeCloud()
        let outcome = await flow(light, cloud: cloud).addBluetoothOnly()
        XCTAssertEqual(outcome, .failed(.netTypeRejected(3)))
        XCTAssertEqual(cloud.calls, ["home"])
    }

    func testCancellationEndsAsAbortedAndNeverChangesTheLight() async {
        let changing: Set<UInt8> = [2, 4, 5, 9, 28]
        for step in 0..<2 {
            let light = light(), cloud = FakeCloud()
            let sut = flow(light, cloud: cloud)
            let task = Task { step == 0 ? await sut.connectWifi(ssid: "Net", password: "x") : await sut.addBluetoothOnly() }
            task.cancel()
            let outcome = await task.value
            XCTAssertEqual(outcome, .aborted)
            XCTAssertTrue(Set(light.commands()).isDisjoint(with: changing))
            XCTAssertFalse(cloud.calls.contains("wifiAdd") || cloud.calls.contains("bleAdd"))
            XCTAssertGreaterThanOrEqual(light.disconnects, 1)
        }
    }

    func testASilentLightIsALinkFailureAndNothingIsSent() async {
        let light = FakeLight([:])
        let outcome = await flow(light).connectWifi(ssid: "Net", password: "x")
        XCTAssertEqual(outcome, .failed(.link("light-silent")))
        XCTAssertFalse(light.commands().contains(4))
    }

    func testTheLightsOwnMacWinsOverADisagreeingAdvert() async {
        let light = light(extra: [7: [json(#"{"code":0,"payload":{"MAC":"11:22:33:44:55:66","MID":"M1"}}"#)]])
        let outcome = await flow(light).connectWifi(ssid: "Net", password: "x")
        XCTAssertNotEqual(outcome, .failed(.link("mac-mismatch")))
        XCTAssertTrue(light.commands().contains(4))
    }

    func testAWifiStateThatNeverAnswersIsALinkFailureNotWeakWifi() async {
        let light = light(extra: [3: []])
        let outcome = await flow(light).connectWifi(ssid: "Net", password: "x")
        XCTAssertEqual(outcome, .failed(.link("wifi-state-no-reply")))
    }

    // MARK: config

    func testConfigDecodesFromAPlistAndRejectsBadValues() throws {
        let plist: [String: Any] = [
            "connectTimeoutSeconds": 20.0, "replyTimeoutSeconds": 15.0, "scanMaxNetworks": 20, "disconnectSettleSeconds": 3.0,
            "joinPollIntervalSeconds": 2.0, "joinPollAttempts": 30, "joinSuccessStates": [4, 6], "serverKey": "server",
            "netStatePollIntervalSeconds": 2.0, "netStatePollAttempts": 10, "cloudPollIntervalSeconds": 5.0,
            "cloudPollAttempts": 12, "protocol2Manufacturers": [23127], "wifiBleManufacturers": [23116]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let decoded = try PropertyListDecoder().decode(BriturnAddConfig.self, from: data)
        try decoded.validate()
        XCTAssertNil(decoded.serverApp)
        XCTAssertEqual(decoded.joinSuccessStates, [4, 6])
        var bad = plist
        bad["joinPollAttempts"] = 0
        let badConfig = try PropertyListDecoder().decode(BriturnAddConfig.self,
                                                         from: PropertyListSerialization.data(fromPropertyList: bad, format: .xml, options: 0))
        XCTAssertThrowsError(try badConfig.validate())
    }
}
