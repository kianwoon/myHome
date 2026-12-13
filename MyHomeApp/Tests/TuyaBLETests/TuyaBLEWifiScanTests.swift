import XCTest
@testable import TuyaBLE

/// Wi-Fi list scan over Bluetooth (code 0x801E, list in a 0x801F notification with subcode 3): the
/// request bytes, the list parse, the combosFlag gate and the session flow. Fake values only.
final class TuyaBLEWifiScanTests: XCTestCase {
    private let vectors = Vectors.shared
    private let peripheral = "peripheral-A"
    private let listHeader: [UInt8] = [0x00, 0x00, 0x00, 0x03]

    private func json(_ text: String) -> [UInt8] { Array(text.utf8) }

    /// The live tail shape: fwKey(16), zigbeeMac(0), OTA(0), packetMaxSize 0x03c0, optional securityLevel, combosFlag.
    private func infoPayload(base: [UInt8] = [], capability: [UInt8] = [0x08, 0x01, 0x20], withLevel: Bool = true,
                             combos: UInt8? = 0x0F) -> [UInt8] {
        var payload = base
        payload += [UInt8](repeating: 0, count: TuyaBLEDeviceInfo.variableTailStart - payload.count)
        payload.replaceSubrange(TuyaBLEDeviceInfo.capabilityRange, with: capability)
        payload += [16] + [UInt8](repeating: 0xAB, count: 16)
        payload += [0, 0]
        payload += [2, 0x03, 0xC0]
        if withLevel { payload += [1, 0] }
        if let combos { payload += [1, combos] }
        return payload
    }

    private var sessionBase: [UInt8] { Array(vectors.dict("deviceInfoReply").bytes("payloadHex")) }

    // MARK: - Request

    func testRequestPayloadIsHeaderThenCountJSON() throws {
        XCTAssertEqual(try TuyaBLEWifiScan.requestPayload(count: 20), [0, 0, 0, 3] + json("{\"cnt\":20}"))
        XCTAssertThrowsError(try TuyaBLEWifiScan.requestPayload(count: 0))
    }

    // MARK: - List parse

    func testParsesSsidAndRssiUnderEitherKey() {
        let list = TuyaBLEWifiScan.parseList(json("{\"wifi_list\":[{\"ssid\":\"fake-a\",\"rssi\":-40},{\"ssid\":\"fake-b\",\"signal\":-70,\"ch\":6}]}"))
        XCTAssertEqual(list, [TuyaBLEWifiNetwork(ssid: "fake-a", rssi: -40), TuyaBLEWifiNetwork(ssid: "fake-b", rssi: -70)])
        XCTAssertEqual(TuyaBLEWifiScan.otherEntryKeys(json("{\"wifi_list\":[{\"ssid\":\"x\",\"signal\":-70,\"ch\":6,\"auth\":1}]}")),
                       ["auth", "ch"])
    }

    func testUnescapedBackslashInSsidSurvives() {
        // The device may send a lone backslash; like the SDK, every backslash is doubled before parsing.
        let list = TuyaBLEWifiScan.parseList(json("{\"wifi_list\":[{\"ssid\":\"fake\\net\",\"rssi\":-50}]}"))
        XCTAssertEqual(list, [TuyaBLEWifiNetwork(ssid: "fake\\net", rssi: -50)])
    }

    func testMissingRssiIsNilAndEntryWithoutSsidIsSkipped() {
        let list = TuyaBLEWifiScan.parseList(json("{\"wifi_list\":[{\"ssid\":\"fake-a\"},{\"rssi\":-30},{\"ssid\":\"\",\"rssi\":-20}]}"))
        XCTAssertEqual(list, [TuyaBLEWifiNetwork(ssid: "fake-a", rssi: nil)])
    }

    func testEmptyListIsEmptyAndGarbageIsNil() {
        XCTAssertEqual(TuyaBLEWifiScan.parseList(json("{\"wifi_list\":[]}")), [])
        XCTAssertNil(TuyaBLEWifiScan.parseList(json("not json")))
        XCTAssertNil(TuyaBLEWifiScan.parseList(json("{\"other\":1}")))
        XCTAssertNil(TuyaBLEWifiScan.parseList([]))
        // A trailing NUL from the device is tolerated.
        XCTAssertEqual(TuyaBLEWifiScan.parseList(json("{\"wifi_list\":[]}") + [0]), [])
    }

    func testSubcodeComesFromBytesTwoAndThree() {
        XCTAssertEqual(TuyaBLEWifiScan.subcode([0, 0, 0, 3] + json("{}")), 3)
        XCTAssertEqual(TuyaBLEWifiScan.subcode([0, 0, 0, 4] + json("{}")), 4)
        XCTAssertEqual(TuyaBLEWifiScan.subcode([4]), 4)
        XCTAssertNil(TuyaBLEWifiScan.subcode([]))
        XCTAssertEqual(TuyaBLEWifiScan.topLevelKeys(json("{\"b\":1,\"a\":\"secret\"}")), ["a", "b"])
    }

    // MARK: - combosFlag

    func testCombosFlagBitZeroGatesTheScanWithAndWithoutTheSecurityFlag() {
        XCTAssertTrue(TuyaBLEWifiCapabilities(payload: infoPayload()).scanSupported)
        XCTAssertFalse(TuyaBLEWifiCapabilities(payload: infoPayload(combos: 0x0E)).scanSupported)
        XCTAssertFalse(TuyaBLEWifiCapabilities(payload: infoPayload(combos: nil)).scanSupported)
        let plain = infoPayload(capability: [0x08, 0x00, 0x20], withLevel: false)
        XCTAssertTrue(TuyaBLEWifiCapabilities(payload: plain).scanSupported)
        XCTAssertFalse(TuyaBLEWifiCapabilities(payload: infoPayload(capability: [0x08, 0x00, 0x20], withLevel: false, combos: 0x02)).scanSupported)
        // With the flag set the field after packetMaxSize is the securityLevel, not combosFlag.
        XCTAssertFalse(TuyaBLEWifiCapabilities(payload: infoPayload(withLevel: true, combos: nil)).scanSupported)
    }

    // MARK: - Session

    private func config(response: TimeInterval = 1) -> TuyaBLEConfig {
        TuyaBLEConfig(findTimeout: 0.5, connectTimeout: 1, responseTimeout: response, confirmTimeout: 1, ivSource: fixedIV)
    }

    private func connected(info: [UInt8]) async throws -> (TuyaBLESession, FakeDevice) {
        let device = FakeDevice(credentials: vectors.credentials, infoPayload: info, srand: vectors.srand)
        let transport = FakeTransport(reports: [advertReport(id: peripheral, vectors.dict("adverts")["bound"] as! [String: Any])],
                                      device: device)
        let session = try await TuyaBLESession.connect(credentials: vectors.credentials, transport: transport, config: config())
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

    private func sentScan(_ device: FakeDevice) -> Bool { device.sentCodes.contains(.fetchWifiList) }

    func testNotificationSubcodeThreeFulfilsTheScan() async throws {
        let (session, device) = try await connected(info: infoPayload(base: sessionBase))
        let scan = Task { try await session.scanWifi(count: 20, timeoutSeconds: 3) }
        let sent = await waitUntil { self.sentScan(device) }
        XCTAssertTrue(sent)
        // An unknown subcode and a progress notification in between do not end the scan.
        device.push(.activateStatus, [0, 0, 0, 9] + json("{\"x\":1}"))
        device.push(.activateStatus, [0, 0, 0, 4] + json("{\"type\":0,\"stage\":2,\"status\":1}"))
        device.push(.activateStatus, listHeader + json("{\"wifi_list\":[{\"ssid\":\"fake-a\",\"rssi\":-45}]}"))
        let found = try await scan.value
        XCTAssertEqual(found, [TuyaBLEWifiNetwork(ssid: "fake-a", rssi: -45)])
        let request = try XCTUnwrap(device.messages.last)
        XCTAssertEqual(request.code, .fetchWifiList)
        XCTAssertEqual(request.payload, [0, 0, 0, 3] + json("{\"cnt\":20}"))
        let progress = await session.wifiProgress
        XCTAssertEqual(progress, [TuyaBLEWifiProgress(type: 0, stage: 2, status: 1, header: [0, 0, 0, 4])])
    }

    func testUnsupportedDeviceThrowsWithoutSending() async throws {
        let (session, device) = try await connected(info: infoPayload(base: sessionBase, combos: 0x0E))
        do {
            _ = try await session.scanWifi(count: 20, timeoutSeconds: 3)
            XCTFail("expected wifiScanUnsupported")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .wifiScanUnsupported)
        }
        XCTAssertFalse(sentScan(device))
    }

    func testNoListWithinTheTimeoutThrowsTimeoutAndAllowsANewScan() async throws {
        let (session, device) = try await connected(info: infoPayload(base: sessionBase))
        do {
            _ = try await session.scanWifi(count: 5, timeoutSeconds: 0.2)
            XCTFail("expected timeout")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .timeout("wifi scan"))
        }
        let again = Task { try await session.scanWifi(count: 5, timeoutSeconds: 3) }
        let sent = await waitUntil { device.sentCodes.filter { $0 == .fetchWifiList }.count == 2 }
        XCTAssertTrue(sent)
        device.push(.activateStatus, listHeader + json("{\"wifi_list\":[]}"))
        let found = try await again.value
        XCTAssertEqual(found, [])
    }

    func testDisconnectFailsTheWaitingScan() async throws {
        let (session, device) = try await connected(info: infoPayload(base: sessionBase))
        let scan = Task { try await session.scanWifi(count: 5, timeoutSeconds: 5) }
        let sent = await waitUntil { self.sentScan(device) }
        XCTAssertTrue(sent)
        device.drop()
        do {
            _ = try await scan.value
            XCTFail("expected disconnected")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .disconnected)
        }
    }

    func testListThatDoesNotParseFailsTheScan() async throws {
        let (session, device) = try await connected(info: infoPayload(base: sessionBase))
        let scan = Task { try await session.scanWifi(count: 5, timeoutSeconds: 3) }
        let sent = await waitUntil { self.sentScan(device) }
        XCTAssertTrue(sent)
        device.push(.activateStatus, listHeader + json("garbage"))
        do {
            _ = try await scan.value
            XCTFail("expected badFrame")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .badFrame("wifi list"))
        }
    }
}
