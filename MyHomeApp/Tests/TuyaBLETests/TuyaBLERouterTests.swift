import CommonCrypto
import XCTest
@testable import TuyaBLE

/// A transport that hears adverts on demand and hands out a fresh scripted device per connect
/// (a disconnected FakeDevice cannot be reused: its notification stream has finished).
final class RouterFakeTransport: TuyaBLETransport, @unchecked Sendable {
    private let lock = NSLock()
    private let makeDevice: () -> FakeDevice
    private var sink: AsyncStream<TuyaBLEAdvertReport>.Continuation?
    private var made: [FakeDevice] = []
    private var connects: [String] = []
    var connectError: Error?
    /// Seconds a connect takes before it returns (a slow radio).
    var connectDelay: TimeInterval = 0

    init(makeDevice: @escaping () -> FakeDevice) { self.makeDevice = makeDevice }

    var devices: [FakeDevice] { lock.lock(); defer { lock.unlock() }; return made }
    var connectedTo: [String] { lock.lock(); defer { lock.unlock() }; return connects }
    var hasListener: Bool { lock.lock(); defer { lock.unlock() }; return sink != nil }

    func adverts() -> AsyncStream<TuyaBLEAdvertReport> {
        AsyncStream { continuation in
            self.lock.lock(); self.sink = continuation; self.lock.unlock()
        }
    }

    func hear(_ report: TuyaBLEAdvertReport) {
        lock.lock(); let current = sink; lock.unlock()
        current?.yield(report)
    }

    /// The protocol version each connect asked for (3 for the plain `connect`).
    var connectedVersions: [UInt8] { lock.lock(); defer { lock.unlock() }; return versions }
    private var versions: [UInt8] = []

    func connect(_ peripheralID: String, timeout: TimeInterval, protocolVersion: UInt8) async throws -> TuyaBLELink {
        lock.lock(); versions.append(protocolVersion); lock.unlock()
        let delay = begin(peripheralID)
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        return try finish()
    }

    func connect(_ peripheralID: String, timeout: TimeInterval) async throws -> TuyaBLELink {
        try await connect(peripheralID, timeout: timeout, protocolVersion: 3)
    }

    private func begin(_ peripheralID: String) -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        connects.append(peripheralID)
        return connectDelay
    }

    private func finish() throws -> TuyaBLELink {
        lock.lock(); defer { lock.unlock() }
        if let connectError { throw connectError }
        let device = makeDevice()
        made.append(device)
        return device
    }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return date }
    func advance(_ seconds: TimeInterval) { lock.lock(); date = date.addingTimeInterval(seconds); lock.unlock() }
}

final class TuyaBLERouterTests: XCTestCase {
    private let vectors = Vectors.shared
    private let peripheral = "peripheral-A"
    private let clock = TestClock()

    private func config(idle: Double = 5, attempt: Double = 3, response: Double = 1, confirm: Double = 1) -> TuyaBLERouterConfig {
        TuyaBLERouterConfig(heardWindowSeconds: 30, connectTimeoutSeconds: 1, responseTimeoutSeconds: response,
                            confirmTimeoutSeconds: confirm, attemptTimeoutSeconds: attempt, idleSeconds: idle,
                            disconnectTimeoutSeconds: 1)
    }

    private func transport(behavior: @escaping () -> FakeDevice.SetBehavior = { .echoAfterAck },
                           mute: Bool = false) -> RouterFakeTransport {
        RouterFakeTransport {
            let device = FakeDevice(credentials: Vectors.shared.credentials,
                                    infoPayload: Vectors.shared.dict("deviceInfoReply").bytes("payloadHex"),
                                    srand: Vectors.shared.srand)
            device.setBehavior = behavior()
            device.mute = mute
            return device
        }
    }

    private func router(_ transport: RouterFakeTransport, _ config: TuyaBLERouterConfig? = nil) -> TuyaBLERouter {
        let clock = self.clock
        return TuyaBLERouter(transport: transport, config: config ?? self.config(), now: { clock.now })
    }

    private var advert: TuyaBLEAdvertReport { advertReport(id: peripheral, vectors.dict("adverts")["bound"] as! [String: Any]) }
    private let on = [TuyaBLEDataPoint(id: 1, value: .bool(true))]
    private let off = [TuyaBLEDataPoint(id: 1, value: .bool(false))]

    private func waitUntil(_ timeout: TimeInterval = 2, _ condition: @escaping () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await condition()
    }

    private func started(_ transport: RouterFakeTransport, _ config: TuyaBLERouterConfig? = nil) async -> TuyaBLERouter {
        let router = router(transport, config)
        await router.start()
        // The advert stream is opened by the scan task a moment after start().
        _ = await waitUntil { transport.hasListener }
        transport.hear(advert)
        let uuid = vectors.credentials.uuid
        _ = await waitUntil { await router.isNearby(uuid: uuid) }
        return router
    }

    // MARK: - Nearby

    func testNearbyOnlyWhileRunningAndWithinTheHeardWindow() async {
        let transport = transport()
        let router = router(transport)
        let uuid = vectors.credentials.uuid
        var nearby = await router.isNearby(uuid: uuid)
        XCTAssertFalse(nearby, "not started")
        await router.start()
        _ = await waitUntil { transport.hasListener }
        nearby = await router.isNearby(uuid: uuid)
        XCTAssertFalse(nearby, "nothing heard yet")
        transport.hear(advert)
        let heard = await waitUntil { await router.isNearby(uuid: uuid) }
        XCTAssertTrue(heard)
        let other = await router.isNearby(uuid: "someone-else")
        XCTAssertFalse(other)
        clock.advance(29)
        nearby = await router.isNearby(uuid: uuid)
        XCTAssertTrue(nearby, "inside the window")
        clock.advance(2)
        nearby = await router.isNearby(uuid: uuid)
        XCTAssertFalse(nearby, "window passed")
        transport.hear(advert)
        let again = await waitUntil { await router.isNearby(uuid: uuid) }
        XCTAssertTrue(again, "a new advert refreshes it")
        await router.stop()
        nearby = await router.isNearby(uuid: uuid)
        XCTAssertFalse(nearby, "stop forgets what was heard")
    }

    /// A protocol 4 (FD50) advert counts as heard, and the router reports the protocol it saw
    /// (an incomplete or beacon advert does not count).
    func testProtocol4AdvertMakesADeviceNearbyWithItsProtocol() async throws {
        let transport = transport()
        let router = router(transport)
        await router.start()
        _ = await waitUntil { transport.hasListener }
        let fd50 = (vectors.json["v4"] as! [String: Any])["adverts"] as! [String: Any]
        let uuid = vectors.credentials.uuid
        transport.hear(v4AdvertReport(id: "fan-compressed", fd50["compressed"] as! [String: Any]))
        // The stream is ordered: once this classic advert (another uuid) is recorded, every v4
        // advert before it has been processed too.
        let otherUUID = "otheruuid0123456"
        let productID = Array("otherpid".utf8)
        let key = TuyaBLECrypto.md5(productID)
        let cipher = try TuyaBLECrypto.cbc(CCOperation(kCCEncrypt), Array(otherUUID.utf8), key: key, iv: key)
        let classic = TuyaBLEAdvertisement(serviceData: ["A201": [0] + productID],
                                           manufacturerData: [0xD0, 0x07, 0x80, 3, 0, 0, 0, 0] + cipher)
        transport.hear(TuyaBLEAdvertReport(peripheralID: "classic-other", rssi: -50, advertisement: classic))
        let heard = await waitUntil { await router.isNearby(uuid: otherUUID) }
        XCTAssertTrue(heard, "the protocol 3 advert is counted")
        var nearby = await router.isNearby(uuid: uuid)
        XCTAssertFalse(nearby, "a compressed v4 identity cannot be decoded, so it does not count")
        var advertised = await router.advertisedProtocol(uuid: otherUUID)
        XCTAssertEqual(advertised, 3)
        transport.hear(v4AdvertReport(id: "fan-bound", fd50["boundV2Enabled"] as! [String: Any]))
        nearby = await waitUntil { await router.isNearby(uuid: uuid) }
        XCTAssertTrue(nearby, "a decoded v4 advert counts")
        advertised = await router.advertisedProtocol(uuid: uuid)
        XCTAssertEqual(advertised, 4)
        let all = await router.nearbyUUIDs()
        XCTAssertEqual(all, [otherUUID, uuid])
        // The connect asks the transport for the protocol the advert carried.
        _ = try? await router.set(credentials: vectors.credentials, dps: on)
        XCTAssertEqual(transport.connectedTo, ["fan-bound"])
        XCTAssertEqual(transport.connectedVersions, [4])
        await router.stop()
        advertised = await router.advertisedProtocol(uuid: uuid)
        XCTAssertNil(advertised, "stopped")
    }

    // MARK: - set

    func testSetConnectsConfirmsAndKeepsTheLinkForReuse() async throws {
        let transport = transport()
        let router = await started(transport)
        let first = try await router.set(credentials: vectors.credentials, dps: on)
        XCTAssertEqual(first, on)
        let second = try await router.set(credentials: vectors.credentials, dps: off)
        XCTAssertEqual(second, off)
        XCTAssertEqual(transport.connectedTo, [peripheral], "one connect serves both commands")
        XCTAssertEqual(transport.devices.count, 1)
        XCTAssertEqual(transport.devices[0].messages.filter { $0.code == .sendDPs }.count, 2)
        XCTAssertFalse(transport.devices[0].disconnected, "link stays up during the idle time")
        await router.stop()
        XCTAssertTrue(transport.devices[0].disconnected, "stop closes every link")
    }

    func testConcurrentSetsOnOneDeviceShareOneLinkInOrder() async throws {
        let transport = transport()
        let router = await started(transport)
        let credentials = vectors.credentials
        let on = self.on, off = self.off
        async let one = router.set(credentials: credentials, dps: on)
        async let two = router.set(credentials: credentials, dps: off)
        let (a, b) = try await (one, two)
        XCTAssertEqual(a, on)
        XCTAssertEqual(b, off)
        XCTAssertEqual(transport.connectedTo.count, 1, "serialized: the second waits for the first, never a busy connect")
        let order = transport.devices[0].messages.filter { $0.code == .sendDPs }.map { hexString($0.payload) }
        XCTAssertEqual(Set(order), ["01010101", "01010100"])
        await router.stop()
    }

    func testIdleTimeClosesTheLinkAndTheNextSetReconnects() async throws {
        let transport = transport()
        let router = await started(transport, config(idle: 0.1))
        _ = try await router.set(credentials: vectors.credentials, dps: on)
        let closed = await waitUntil { transport.devices.first?.disconnected == true }
        XCTAssertTrue(closed, "idle time passed")
        _ = try await router.set(credentials: vectors.credentials, dps: off)
        XCTAssertEqual(transport.connectedTo.count, 2, "a fresh connect after the idle close")
        await router.stop()
    }

    func testAnUnconfirmedSetFailsClosesTheLinkAndTheNextSetStartsFresh() async throws {
        var behavior = FakeDevice.SetBehavior.ackOnly
        let lock = NSLock()
        let transport = transport(behavior: { lock.lock(); defer { lock.unlock() }; return behavior })
        let router = await started(transport, config(confirm: 0.2))
        do {
            _ = try await router.set(credentials: vectors.credentials, dps: on)
            XCTFail("the device never reported the change")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .notConfirmed, "sent, but the device never reported it")
        }
        XCTAssertTrue(transport.devices[0].disconnected, "a failed link is never reused")
        lock.lock(); behavior = .echoAfterAck; lock.unlock()
        let echoed = try await router.set(credentials: vectors.credentials, dps: on)
        XCTAssertEqual(echoed, on)
        XCTAssertEqual(transport.devices.count, 2)
        await router.stop()
    }

    /// The attempt budget can run out after the write went out (the confirm wait is longer than the
    /// budget): that is "sent, not confirmed", not "never reached", and exactly one write was sent.
    func testTheBudgetEndingAfterTheWriteIsNotConfirmedNotATimeout() async throws {
        let transport = transport(behavior: { .ackOnly })
        let router = await started(transport, config(attempt: 0.4, confirm: 5))
        do {
            _ = try await router.set(credentials: vectors.credentials, dps: on)
            XCTFail("the device never reported the change")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .notConfirmed)
        }
        XCTAssertEqual(transport.devices[0].messages.filter { $0.code == .sendDPs }.count, 1)
        await router.stop()
    }

    /// A budget that ends before the write is still a plain timeout (nothing was sent).
    func testTheBudgetEndingBeforeTheWriteStaysATimeout() async throws {
        let transport = transport()
        transport.connectDelay = 0.5
        let router = await started(transport, config(attempt: 0.2))
        do {
            _ = try await router.set(credentials: vectors.credentials, dps: on)
            XCTFail("the connect outlasts the attempt budget")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .timeout("bluetooth attempt"))
        }
        await router.stop()
    }

    func testLastHeardIsTheLastAdvertIgnoringTheWindowAndCommands() async throws {
        let transport = transport()
        let router = router(transport)
        let uuid = vectors.credentials.uuid
        var seen = await router.lastHeard(uuid: uuid)
        XCTAssertNil(seen, "not started")
        await router.start()
        _ = await waitUntil { transport.hasListener }
        seen = await router.lastHeard(uuid: uuid)
        XCTAssertNil(seen, "nothing heard yet")
        let first = clock.now
        transport.hear(advert)
        _ = await waitUntil { await router.isNearby(uuid: uuid) }
        seen = await router.lastHeard(uuid: uuid)
        XCTAssertEqual(seen, first)
        clock.advance(120)
        let nearby = await router.isNearby(uuid: uuid)
        XCTAssertFalse(nearby, "past the 30 s route window")
        seen = await router.lastHeard(uuid: uuid)
        XCTAssertEqual(seen, first, "the heard time is kept past the window")
        clock.advance(-120)
        _ = try await router.set(credentials: vectors.credentials, dps: on)
        clock.advance(120)
        seen = await router.lastHeard(uuid: uuid)
        XCTAssertEqual(seen, first, "an answered command is not an advert")
        await router.stop()
        seen = await router.lastHeard(uuid: uuid)
        XCTAssertNil(seen, "stopped")
    }

    func testASilentDeviceFailsWithinTheAttemptBudget() async throws {
        let transport = transport(mute: true)
        let router = await started(transport, config(attempt: 0.3, response: 5))
        let began = Date()
        do {
            _ = try await router.set(credentials: vectors.credentials, dps: on)
            XCTFail("expected a timeout")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .timeout("bluetooth attempt"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        await router.stop()
    }

    func testAnAttemptThatTimedOutNeverWritesAfterwards() async throws {
        let transport = transport()
        transport.connectDelay = 0.5
        let router = await started(transport, config(attempt: 0.2))
        do {
            _ = try await router.set(credentials: vectors.credentials, dps: on)
            XCTFail("the connect outlasts the attempt budget")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .timeout("bluetooth attempt"))
        }
        // The slow connect finishes (and logs in) behind the caller's back; it must not write.
        let connected = await waitUntil { transport.devices.first?.messages.count == 2 }
        XCTAssertTrue(connected, "login ran")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(transport.devices[0].messages.filter { $0.code == .sendDPs }.isEmpty, "no write after the caller gave up")
        await router.stop()
    }

    func testSetWithoutAnAdvertFailsAsNotFoundAndConnectErrorsSurface() async throws {
        let transport = transport()
        let router = router(transport)
        await router.start()
        do {
            _ = try await router.set(credentials: vectors.credentials, dps: on)
            XCTFail("never heard")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .deviceNotFound)
        }
        XCTAssertTrue(transport.connectedTo.isEmpty)
        _ = await waitUntil { transport.hasListener }
        transport.hear(advert)
        let uuid = vectors.credentials.uuid
        _ = await waitUntil { await router.isNearby(uuid: uuid) }
        transport.connectError = TuyaBLEError.busy
        do {
            _ = try await router.set(credentials: vectors.credentials, dps: on)
            XCTFail("connect failed")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .busy)
        }
        await router.stop()
    }

    func testSetAfterStopFails() async throws {
        let transport = transport()
        let router = await started(transport)
        await router.stop()
        do {
            _ = try await router.set(credentials: vectors.credentials, dps: on)
            XCTFail("stopped")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .bluetoothUnavailable)
        }
        XCTAssertTrue(transport.connectedTo.isEmpty)
    }

    // MARK: - Config

    func testConfigValidationRejectsUnusableDurations() throws {
        try config().validate()
        var bad = config()
        bad.attemptTimeoutSeconds = 0
        XCTAssertThrowsError(try bad.validate())
        bad = config()
        bad.heardWindowSeconds = .nan
        XCTAssertThrowsError(try bad.validate())
        bad = config()
        bad.idleSeconds = -1
        XCTAssertThrowsError(try bad.validate())
        bad = config(idle: 0)
        XCTAssertNoThrow(try bad.validate())
    }

    // MARK: - Wi-Fi

    /// DEVICE_INFO with a PSK tail (capability bit 8, level 0, packet size 960).
    private func pskInfoPayload() -> [UInt8] {
        var payload = Vectors.shared.dict("deviceInfoReply").bytes("payloadHex")
        payload += [UInt8](repeating: 0, count: TuyaBLEDeviceInfo.variableTailStart - payload.count)
        payload.replaceSubrange(TuyaBLEDeviceInfo.capabilityRange, with: [0x08, 0x01, 0x20])
        return payload + [1, 0xAB, 0, 0, 2, 0x03, 0xC0, 1, 0, 1, 0x0F]
    }

    func testWifiGoesOverThePSKChannelAndTheLinkIsHeldForTheJoin() async throws {
        let transport = RouterFakeTransport {
            FakeDevice(credentials: Vectors.shared.credentials, infoPayload: self.pskInfoPayload(), srand: Vectors.shared.srand)
        }
        let router = await started(transport, config(idle: 0))
        let wifi = TuyaBLEWifiRequest(ssid: "fake-net", password: "fake-pass", env: "fake-env", region: "EU")
        let status = try await router.sendWifi(credentials: vectors.credentials, wifi: wifi, holdLinkSeconds: 5) { _ in
            "{\"code\":\"fake-code\"}"
        }
        XCTAssertEqual(status, 0)
        XCTAssertTrue(transport.devices[0].sentCodes.contains(.sendAppData))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(transport.devices[0].disconnected, "the link outlives idleSeconds while the device joins")
        await router.stop()
    }

    func testWifiWithNoHoldLetsGoOfTheDeviceRightAfterItAnswers() async throws {
        let transport = RouterFakeTransport {
            FakeDevice(credentials: Vectors.shared.credentials, infoPayload: self.pskInfoPayload(), srand: Vectors.shared.srand)
        }
        let router = await started(transport, config(idle: 5))
        let wifi = TuyaBLEWifiRequest(ssid: "fake-net", password: "fake-pass", env: "fake-env", region: "EU")
        let status = try await router.sendWifi(credentials: vectors.credentials, wifi: wifi, holdLinkSeconds: 0) { _ in
            "{\"code\":\"fake-code\"}"
        }
        XCTAssertEqual(status, 0)
        let released = await waitUntil(1) { transport.devices[0].disconnected }
        XCTAssertTrue(released, "released at once, not after idleSeconds")
        await router.stop()
    }

    func testWifiProgressTheDeviceReportsIsReadableWhileTheLinkIsHeld() async throws {
        let transport = RouterFakeTransport {
            let device = FakeDevice(credentials: Vectors.shared.credentials, infoPayload: self.pskInfoPayload(),
                                    srand: Vectors.shared.srand)
            device.wifiProgressPayload = [UInt8(4)] + Array("{\"type\":0,\"stage\":3,\"status\":1}".utf8)
            return device
        }
        let router = await started(transport, config(idle: 0))
        let before = await router.wifiProgress(uuid: vectors.credentials.uuid)
        XCTAssertEqual(before, [], "no link yet")
        let wifi = TuyaBLEWifiRequest(ssid: "fake-net", password: "fake-pass", env: "fake-env", region: "EU")
        _ = try await router.sendWifi(credentials: vectors.credentials, wifi: wifi, holdLinkSeconds: 5) { _ in
            "{\"code\":\"fake-code\"}"
        }
        let reported = await waitUntil { await router.wifiProgress(uuid: self.vectors.credentials.uuid).count == 1 }
        XCTAssertTrue(reported)
        let last = await router.wifiProgress(uuid: vectors.credentials.uuid).last
        XCTAssertEqual(last?.stage, 3)
        XCTAssertEqual(last?.status, 1)
        await router.stop()
    }

    func testWifiSendsNothingWhenTheConfigStepFails() async throws {
        let transport = RouterFakeTransport {
            FakeDevice(credentials: Vectors.shared.credentials, infoPayload: self.pskInfoPayload(), srand: Vectors.shared.srand)
        }
        let router = await started(transport)
        struct CloudDown: Error {}
        let wifi = TuyaBLEWifiRequest(ssid: "fake-net", password: "fake-pass", env: "fake-env", region: "EU")
        do {
            _ = try await router.sendWifi(credentials: vectors.credentials, wifi: wifi, holdLinkSeconds: 5) { _ in throw CloudDown() }
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error is CloudDown)
        }
        XCTAssertFalse(transport.devices[0].sentCodes.contains(.sendAppData))
        await router.stop()
    }

    // MARK: - Status

    func testStatusReturnsWhatTheDeviceReports() async throws {
        let transport = RouterFakeTransport {
            let device = FakeDevice(credentials: Vectors.shared.credentials,
                                    infoPayload: Vectors.shared.dict("deviceInfoReply").bytes("payloadHex"),
                                    srand: Vectors.shared.srand)
            device.initialState = [TuyaBLEDataPoint(id: 1, value: .bool(false))]
            return device
        }
        var withWindow = config()
        withWindow.statusWindowSeconds = 0.2
        let router = await started(transport, withWindow)
        let points = try await router.status(credentials: vectors.credentials)
        XCTAssertEqual(points, [TuyaBLEDataPoint(id: 1, value: .bool(false))])
        await router.stop()
    }

    func testStatusReadsAreRefusedWhileAWifiSheetIsOpenAndResumeAfter() async throws {
        let transport = RouterFakeTransport {
            let device = FakeDevice(credentials: Vectors.shared.credentials,
                                    infoPayload: Vectors.shared.dict("deviceInfoReply").bytes("payloadHex"),
                                    srand: Vectors.shared.srand)
            device.initialState = [TuyaBLEDataPoint(id: 1, value: .bool(true))]
            return device
        }
        var withWindow = config()
        withWindow.statusWindowSeconds = 0.2
        let router = await started(transport, withWindow)
        await router.pauseStatusReads(true)
        do {
            _ = try await router.status(credentials: vectors.credentials)
            XCTFail("paused while the sheet is open")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .busy)
        }
        XCTAssertTrue(transport.devices.isEmpty, "a paused read never connects")
        await router.pauseStatusReads(false)
        let points = try await router.status(credentials: vectors.credentials)
        XCTAssertEqual(points, [TuyaBLEDataPoint(id: 1, value: .bool(true))])
        await router.stop()
    }

    func testProtocol3StatusWithoutAReplyStillReturnsWhatTheDeviceReports() async throws {
        let transport = RouterFakeTransport {
            let device = FakeDevice(credentials: Vectors.shared.credentials,
                                    infoPayload: Vectors.shared.dict("deviceInfoReply").bytes("payloadHex"),
                                    srand: Vectors.shared.srand)
            device.answersStatus = false
            device.initialState = [TuyaBLEDataPoint(id: 1, value: .bool(false))]
            return device
        }
        var withWindow = config()
        withWindow.statusWindowSeconds = 0.2
        let router = await started(transport, withWindow)
        let points = try await router.status(credentials: vectors.credentials)
        XCTAssertEqual(points, [TuyaBLEDataPoint(id: 1, value: .bool(false))])
        await router.stop()
    }

    func testStatusWithoutAConfiguredWindowNeverConnects() async {
        let transport = transport()
        let router = await started(transport)
        do {
            _ = try await router.status(credentials: vectors.credentials)
            XCTFail("no status window configured")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .invalidValue("statusWindowSeconds"))
        }
        XCTAssertTrue(transport.connectedTo.isEmpty)
        await router.stop()
    }

    func testStatusWindowMustBePositive() {
        var bad = config()
        bad.statusWindowSeconds = 0
        XCTAssertThrowsError(try bad.validate())
    }

    // MARK: - Cloud data point mapping

    func testCloudDataPointMapsBySpecType() {
        let map = TuyaBLECloudDP.dataPoint
        XCTAssertEqual(map("1", .bool(true), "Boolean", []), TuyaBLEDataPoint(id: 1, value: .bool(true)))
        XCTAssertEqual(map("4", .int(70), "Value", []), TuyaBLEDataPoint(id: 4, value: .value(70)))
        XCTAssertEqual(map("4", .double(70), "value", []), TuyaBLEDataPoint(id: 4, value: .value(70)))
        XCTAssertNil(map("4", .double(70.5), "Value", []))
        XCTAssertEqual(map("2", .string("high"), "Enum", ["low", "mid", "high"]), TuyaBLEDataPoint(id: 2, value: .enum(2)))
        XCTAssertNil(map("2", .string("turbo"), "Enum", ["low", "mid", "high"]), "label outside the range")
        XCTAssertEqual(map("5", .string("hi"), "String", []), TuyaBLEDataPoint(id: 5, value: .string("hi")))
        XCTAssertNil(map("1", .bool(true), nil, []), "no spec type: never guessed")
        XCTAssertNil(map("1", .string("00"), "Raw", []))
        XCTAssertNil(map("1", .int(1), "Bitmap", []))
        XCTAssertNil(map("1", .int(1), "Boolean", []), "wrong kind of value")
        XCTAssertNil(map("abc", .bool(true), "Boolean", []), "dp id is not a number")
        XCTAssertNil(map("300", .bool(true), "Boolean", []), "dp id out of range")
    }

    func testDeviceReportMapsBackToCloudScalarsBySpecType() {
        let scalar = TuyaBLECloudDP.scalar
        XCTAssertEqual(scalar(.bool(false), "Boolean", []), .bool(false))
        XCTAssertEqual(scalar(.value(3), "Value", []), .int(3))
        XCTAssertEqual(scalar(.enum(1), "Enum", ["nature", "sleep"]), .string("sleep"))
        XCTAssertNil(scalar(.enum(5), "Enum", ["nature", "sleep"]), "index outside the range")
        XCTAssertNil(scalar(.bool(true), "Value", []), "wire type does not match the spec")
        XCTAssertNil(scalar(.bool(true), nil, []), "no spec type: never guessed")
        XCTAssertNil(scalar(.raw([0]), "Raw", []))
    }
}
