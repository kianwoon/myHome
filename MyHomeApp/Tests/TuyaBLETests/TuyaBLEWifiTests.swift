import XCTest
@testable import TuyaBLE

/// Wi-Fi enable over Bluetooth (docs/tuya-ble-activation.md section 11): the DEVICE_INFO tail, the
/// two payload encodings, and the session flow against a scripted device. Fake values only.
final class TuyaBLEWifiTests: XCTestCase {
    private let vectors = Vectors.shared
    private let peripheral = "peripheral-A"
    private let fakeWifi = TuyaBLEWifiRequest(ssid: "fake-net", password: "fake-pass", env: "fake-env", region: "EU")
    private let fakeReg = "{\"url0\":\"https://example.invalid/a\",\"code\":\"fake-code\",\"pub\":\"fake-pub\"}"
    private let expectedReg = "{\"code\":\"fake-code\",\"pub\":\"fake-pub\",\"url0\":\"https://example.invalid/a\"}"

    /// The tail the live Kitchen Fan reported: fwKey(16), zigbeeMac(0), OTA(0), packetMaxSize 0x03c0,
    /// securityLevel 0 (only with bit 8), combosFlag 0x0f.
    private func infoPayload(base: [UInt8] = [], capability: [UInt8] = [0x08, 0x01, 0x20], packetMax: [UInt8] = [0x03, 0xC0],
                             withLevel: Bool = true, level: UInt8 = 0) -> [UInt8] {
        var payload = base
        payload += [UInt8](repeating: 0, count: TuyaBLEDeviceInfo.variableTailStart - payload.count)
        payload.replaceSubrange(TuyaBLEDeviceInfo.capabilityRange, with: capability)
        payload += [16] + [UInt8](repeating: 0xAB, count: 16)
        payload += [0, 0]
        payload += [UInt8(packetMax.count)] + packetMax
        if withLevel { payload += [1, level] }
        payload += [1, 0x0F]
        return payload
    }

    private var sessionBase: [UInt8] { Array(vectors.dict("deviceInfoReply").bytes("payloadHex")) }

    // MARK: - Tail parse

    func testLiveTailGivesPSKLevelZeroAndPacketSize960() {
        let caps = TuyaBLEWifiCapabilities(payload: infoPayload())
        XCTAssertEqual(caps, TuyaBLEWifiCapabilities(securityFlag: true, securityLevel: 0, packetMaxSize: 960, scanSupported: true))
    }

    func testWithoutBit8NoSecurityLevelIsRead() {
        // Bit 8 clear: the field after packetMaxSize is combosFlag, never the securityLevel.
        let caps = TuyaBLEWifiCapabilities(payload: infoPayload(capability: [0x08, 0x00, 0x20], withLevel: false))
        XCTAssertEqual(caps, TuyaBLEWifiCapabilities(securityFlag: false, securityLevel: nil, packetMaxSize: 960, scanSupported: true))
    }

    func testSecurityLevelValueIsRead() {
        XCTAssertEqual(TuyaBLEWifiCapabilities(payload: infoPayload(level: 2)).securityLevel, 2)
    }

    func testShortOrTruncatedPayloadsParseToNilNotAnError() {
        XCTAssertEqual(TuyaBLEWifiCapabilities(payload: [UInt8](repeating: 0, count: 50)),
                       TuyaBLEWifiCapabilities(securityFlag: false, securityLevel: nil, packetMaxSize: nil))
        // Cut inside packetMaxSize: the flag is known, the size is not.
        let full = infoPayload()
        let cut = Array(full.prefix(TuyaBLEDeviceInfo.variableTailStart + 17 + 1 + 1 + 1 + 1))
        let caps = TuyaBLEWifiCapabilities(payload: cut)
        XCTAssertTrue(caps.securityFlag)
        XCTAssertNil(caps.packetMaxSize)
        XCTAssertNil(caps.securityLevel)
        // Bit 8 set but the tail ends right after the capability bytes.
        let bare = Array(infoPayload().prefix(TuyaBLEDeviceInfo.variableTailStart))
        XCTAssertEqual(TuyaBLEWifiCapabilities(payload: bare),
                       TuyaBLEWifiCapabilities(securityFlag: true, securityLevel: nil, packetMaxSize: nil))
    }

    func testDeviceInfoCarriesTheCapabilities() throws {
        let info = try TuyaBLEDeviceInfo(payload: infoPayload(base: sessionBase))
        XCTAssertEqual(info.wifi.packetMaxSize, 960)
        XCTAssertTrue(info.wifi.securityFlag)
    }

    // MARK: - Payload encodings

    func testJsonHasFixedKeyOrderAndNoEscapedSlashes() throws {
        let json = try TuyaBLEWifiPayload.json(TuyaBLEWifiRequest(ssid: "a/b \"q\"", password: "p\\w", env: "e", region: "EU"), reg: nil)
        XCTAssertEqual(String(decoding: json, as: UTF8.self),
                       "{\"ssid\":\"a/b \\\"q\\\"\",\"pwd\":\"p\\\\w\",\"env\":\"e\",\"region\":\"EU\"}")
    }

    func testJsonWithRegIsDeterministicAndKeepsTheObject() throws {
        let json = String(decoding: try TuyaBLEWifiPayload.json(fakeWifi, reg: fakeReg), as: UTF8.self)
        XCTAssertEqual(json, "{\"ssid\":\"fake-net\",\"pwd\":\"fake-pass\",\"env\":\"fake-env\",\"region\":\"EU\",\"reg\":\(expectedReg)}")
        XCTAssertThrowsError(try TuyaBLEWifiPayload.json(fakeWifi, reg: "[1]")) {
            XCTAssertEqual($0 as? TuyaBLEError, .invalidValue("reg"))
        }
    }

    func testPSKPayloadIsFlagsSubcommandAndJsonWithoutNul() throws {
        let json = try TuyaBLEWifiPayload.json(fakeWifi, reg: fakeReg)
        let payload = try TuyaBLEWifiPayload.pskPayload(json: json, packetMaxSize: 960)
        XCTAssertEqual(Array(payload.prefix(4)), [0x00, 0x00, 0x00, 0x02])
        XCTAssertEqual(Array(payload.dropFirst(4)), json)
        XCTAssertNotEqual(payload.last, 0)
    }

    func testPSKPayloadFitsExactlyAtPacketMaxSizeAndThrowsAboveIt() throws {
        let json = try TuyaBLEWifiPayload.json(fakeWifi, reg: fakeReg)
        let size = json.count + 2
        XCTAssertNoThrow(try TuyaBLEWifiPayload.pskPayload(json: json, packetMaxSize: size))
        XCTAssertThrowsError(try TuyaBLEWifiPayload.pskPayload(json: json, packetMaxSize: size - 1)) {
            XCTAssertEqual($0 as? TuyaBLEError, .payloadTooLarge(size: size, limit: size - 1))
        }
        XCTAssertThrowsError(try TuyaBLEWifiPayload.pskPayload(json: json, packetMaxSize: nil))
    }

    func testLegacyPayloadEndsWithOneNul() throws {
        let json = try TuyaBLEWifiPayload.json(fakeWifi, reg: nil)
        let payload = TuyaBLEWifiPayload.legacyPayload(json: json)
        XCTAssertEqual(payload, json + [0])
    }

    func testRequestNeverPrintsItsSecrets() {
        for text in [String(describing: fakeWifi), String(reflecting: fakeWifi), "\(Mirror(reflecting: fakeWifi).children.count)"] {
            XCTAssertFalse(text.contains("fake-pass") || text.contains("fake-net") || text.contains("fake-env"), text)
        }
        var dumped = ""
        dump(fakeWifi, to: &dumped)
        XCTAssertFalse(dumped.contains("fake-pass") || dumped.contains("fake-net"), dumped)
    }

    func testProgressParsesTheThreeIntegers() {
        let payload = [UInt8(4)] + Array("{\"type\":0,\"stage\":2,\"status\":1}".utf8)
        XCTAssertEqual(TuyaBLEWifiProgress.parse(payload), TuyaBLEWifiProgress(type: 0, stage: 2, status: 1, header: [4]))
        // The header width is a guess: a two-byte subcode (or flags first) parses all the same.
        let wide = [UInt8(0), 4] + Array("{\"type\":0,\"stage\":2,\"status\":1}".utf8)
        XCTAssertEqual(TuyaBLEWifiProgress.parse(wide), TuyaBLEWifiProgress(type: 0, stage: 2, status: 1, header: [0, 4]))
        XCTAssertNil(TuyaBLEWifiProgress.parse([4, 1, 2]))
        XCTAssertNil(TuyaBLEWifiProgress.parse([UInt8(4)] + Array("{\"type\":0}".utf8)))
    }

    // MARK: - Session

    private func config(response: TimeInterval = 1) -> TuyaBLEConfig {
        TuyaBLEConfig(findTimeout: 0.5, connectTimeout: 1, responseTimeout: response, confirmTimeout: 1, ivSource: fixedIV)
    }

    private func connected(info: [UInt8], response: TimeInterval = 1) async throws -> (TuyaBLESession, FakeDevice) {
        let device = FakeDevice(credentials: vectors.credentials, infoPayload: info, srand: vectors.srand)
        let transport = FakeTransport(reports: [advertReport(id: peripheral, vectors.dict("adverts")["bound"] as! [String: Any])],
                                      device: device)
        let session = try await TuyaBLESession.connect(credentials: vectors.credentials, transport: transport,
                                                       config: config(response: response))
        return (session, device)
    }

    private func waitUntil(_ timeout: TimeInterval = 2, _ condition: @escaping () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await condition()
    }

    func testPSKDeviceGetsCode0x801BWithTheCloudConfigAndReturnsTheStatus() async throws {
        let (session, device) = try await connected(info: infoPayload(base: sessionBase))
        device.wifiStatus = 0
        device.push(rawCode: 0x8FFF, [1, 2, 3])   // an unknown code must not disturb the exchange
        let levels = LevelRecorder()
        let status = try await session.sendWifi(fakeWifi) { level in
            await levels.record(level)
            return self.fakeReg
        }
        XCTAssertEqual(status, 0)
        let recorded = await levels.values
        XCTAssertEqual(recorded, [0])
        let sent = try XCTUnwrap(device.messages.last)
        XCTAssertEqual(sent.code, .sendAppData)
        let expected = try TuyaBLEWifiPayload.pskPayload(json: try TuyaBLEWifiPayload.json(fakeWifi, reg: fakeReg), packetMaxSize: 960)
        XCTAssertEqual(sent.payload, expected)
        let open = await session.isOpen
        XCTAssertTrue(open)
    }

    func testPSKStatusByteFromTheDeviceIsReturned() async throws {
        let (session, device) = try await connected(info: infoPayload(base: sessionBase))
        device.wifiStatus = 2
        let status = try await session.sendWifi(fakeWifi) { _ in self.fakeReg }
        XCTAssertEqual(status, 2)
    }

    func testNonPSKDeviceGetsCode28WithJsonAndNul() async throws {
        let info = infoPayload(base: sessionBase, capability: [0x08, 0x00, 0x20], withLevel: false)
        let (session, device) = try await connected(info: info)
        device.wifiStatus = 0
        let status = try await session.sendWifi(fakeWifi) { _ in XCTFail("no security config for a non-PSK device"); return "" }
        XCTAssertEqual(status, 0)
        let sent = try XCTUnwrap(device.messages.last)
        XCTAssertEqual(sent.code, .sendWifiInfo)
        XCTAssertEqual(sent.payload, TuyaBLEWifiPayload.legacyPayload(json: try TuyaBLEWifiPayload.json(fakeWifi, reg: nil)))
    }

    func testTooLargePayloadThrowsAndSendsNothing() async throws {
        let (session, device) = try await connected(info: infoPayload(base: sessionBase, packetMax: [0x00, 0x20]))
        do {
            _ = try await session.sendWifi(fakeWifi) { _ in self.fakeReg }
            XCTFail("expected an error")
        } catch let error as TuyaBLEError {
            guard case .payloadTooLarge(_, let limit) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(limit, 32)
        }
        XCTAssertFalse(device.sentCodes.contains(.sendAppData))
    }

    func testNoReplyReturnsNilAndKeepsTheLinkOpen() async throws {
        let (session, device) = try await connected(info: infoPayload(base: sessionBase), response: 0.3)
        device.answersWifi = false
        let status = try await session.sendWifi(fakeWifi) { _ in self.fakeReg }
        XCTAssertNil(status)
        let open = await session.isOpen
        XCTAssertTrue(open)
    }

    func testProgressNotificationsAreKeptAndUnknownSubcodesIgnored() async throws {
        let (session, device) = try await connected(info: infoPayload(base: sessionBase))
        device.wifiProgressPayload = [UInt8(4)] + Array("{\"type\":0,\"stage\":3,\"status\":1}".utf8)
        _ = try await session.sendWifi(fakeWifi) { _ in self.fakeReg }
        device.push(rawCode: 0x801F, [9, 1, 2])
        let seen = await waitUntil { await session.wifiProgress.count == 1 }
        XCTAssertTrue(seen)
        let progress = await session.wifiProgress
        XCTAssertEqual(progress, [TuyaBLEWifiProgress(type: 0, stage: 3, status: 1, header: [4])])
    }

    func testProtocol3JoinResultIsKeptAndAckedWithZero() async throws {
        let info = infoPayload(base: sessionBase, capability: [0x08, 0x00, 0x20], withLevel: false)
        let (session, device) = try await connected(info: info)
        _ = try await session.sendWifi(fakeWifi) { _ in "" }
        device.push(.wifiJoinResult, [3])
        let seen = await waitUntil { await session.wifiJoinResults == [3] }
        XCTAssertTrue(seen)
        let acked = await waitUntil { device.messages.contains { $0.code == .wifiJoinResult && $0.payload == [0x00] } }
        XCTAssertTrue(acked, "the result is acked with 00 on the same code")
        // A fresh send starts with no results from the earlier attempt.
        _ = try await session.sendWifi(fakeWifi) { _ in "" }
        let cleared = await session.wifiJoinResults
        XCTAssertEqual(cleared, [])
    }

    func testNetStatusAndUnknownDeviceMessagesKeepTheLinkOpen() async throws {
        let (session, device) = try await connected(info: infoPayload(base: sessionBase))
        device.push(.netStatus, [2])
        device.push(rawCode: 0x0777, [1, 2, 3])
        try await Task.sleep(nanoseconds: 100_000_000)
        let open = await session.isOpen
        XCTAssertTrue(open)
        let results = await session.wifiJoinResults
        XCTAssertEqual(results, [])
    }

    func testAnOddReplyAfterTheSendIsNoStatusNotAFailure() async throws {
        let (session, device) = try await connected(info: infoPayload(base: sessionBase))
        device.wifiReplyPayload = [0x00]   // shorter than flags + status
        let status = try await session.sendWifi(fakeWifi) { _ in self.fakeReg }
        XCTAssertNil(status)
        let open = await session.isOpen
        XCTAssertTrue(open)
    }
}

private actor LevelRecorder {
    private(set) var values: [Int] = []
    func record(_ level: Int) { values.append(level) }
}
