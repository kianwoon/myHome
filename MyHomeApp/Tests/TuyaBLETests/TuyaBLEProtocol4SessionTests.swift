import XCTest
@testable import TuyaBLE

/// Protocol 4 session flow against a scripted fake device (no radio): Security V2 login, the bound
/// check, report acknowledgement, 0x0027 writes and the device-info variants.
final class TuyaBLEProtocol4SessionTests: XCTestCase {
    private let vectors = Vectors.shared
    private var v4: [String: Any] { vectors.json["v4"] as! [String: Any] }
    private var reports: [String: Any] { v4["reports"] as! [String: Any] }
    private var write: [String: Any] { v4["write"] as! [String: Any] }
    private let peripheral = "peripheral-fan"

    private var secKey: String { v4["secKey"] as! String }
    private var v2Credentials: TuyaBLECredentials {
        TuyaBLECredentials(deviceID: vectors.string("deviceID"), localKey: vectors.string("localKey"),
                           uuid: vectors.string("uuid"), secKey: secKey)
    }

    private func config(response: TimeInterval = 1) -> TuyaBLEConfig {
        TuyaBLEConfig(findTimeout: 0.5, connectTimeout: 1, responseTimeout: response, confirmTimeout: 1, ivSource: fixedIV)
    }

    private func replyPayload(bound: Bool = true) -> [UInt8] {
        (v4["deviceInfoReply"] as! [String: Any]).bytes(bound ? "payloadHex" : "unboundPayloadHex")
    }

    private func makeDevice(security: TuyaBLESecurity = .v2, bound: Bool = true) -> FakeDevice {
        let device = FakeDevice(credentials: security == .v2 ? v2Credentials : vectors.credentials,
                                infoPayload: replyPayload(bound: bound), srand: vectors.srand, security: security)
        device.headerVersion = 4
        return device
    }

    private func transport(_ device: FakeDevice, advert: String = "boundV2Enabled") -> FakeTransport {
        let vector = (v4["adverts"] as! [String: Any])[advert] as! [String: Any]
        return FakeTransport(reports: [v4AdvertReport(id: peripheral, vector)], device: device)
    }

    private func connect(_ device: FakeDevice, credentials: TuyaBLECredentials? = nil, advert: String = "boundV2Enabled",
                         handshake: TuyaBLEHandshake = TuyaBLEHandshake(), response: TimeInterval = 1) async throws -> (TuyaBLESession, FakeTransport) {
        let transport = transport(device, advert: advert)
        let session = try await TuyaBLESession.connect(credentials: credentials ?? v2Credentials, transport: transport,
                                                       config: config(response: response), handshake: handshake)
        return (session, transport)
    }

    private func waitUntil(_ timeout: TimeInterval = 2, _ condition: @escaping () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await condition()
    }

    private var reportDataPoints: [TuyaBLEDataPoint] {
        [TuyaBLEDataPoint(id: 1, value: .bool(true)), TuyaBLEDataPoint(id: 3, value: .value(215)),
         TuyaBLEDataPoint(id: 5, value: .string("hello")), TuyaBLEDataPoint(id: 6, value: .enum(2)),
         TuyaBLEDataPoint(id: 9, value: .raw([0xDE, 0xAD, 0xBE, 0xEF])), TuyaBLEDataPoint(id: 10, value: .bitmap([1, 2]))]
    }

    // MARK: - Login and pair

    func testSecurityV2LoginPairStatusAndWriteOverAFoundDevice() async throws {
        let device = makeDevice()
        device.statusReportPayload = reports.bytes("report8006Hex")
        let (session, transport) = try await connect(device)

        // The advert said protocol 4, so the transport was asked for protocol 4 on that peripheral.
        XCTAssertEqual(transport.connectedTo, [peripheral])
        XCTAssertEqual(transport.protocolsRequested, [4])
        XCTAssertEqual(device.sentCodes, [.deviceInfo, .pair])
        XCTAssertEqual(device.messages[0].payload, [0x00, 0x14], "device info announces the 2-byte capacity")
        XCTAssertEqual(device.frameVersions, [4, 4], "marker 0x40, then the reply's version")
        let pairSent = device.messages[1].payload
        XCTAssertEqual(hexString(Array(pairSent.prefix(TuyaBLERequests.pairPayloadLength))),
                       (v4["pairRequest"] as! [String: Any])["payloadHex"] as? String,
                       "the classic part of the pair payload differs from the vector")
        XCTAssertEqual(pairSent.count, TuyaBLERequests.pairPayloadLength + TuyaBLERequests.v2PairMarker.count
                       + 2 * TuyaBLECredentials.secKeyLength + TuyaBLERequests.v2PairTrailer.count)
        XCTAssertEqual(Array(pairSent.suffix(TuyaBLERequests.v2PairTrailer.count)), TuyaBLERequests.v2PairTrailer)
        let info = await session.deviceInfo
        XCTAssertEqual(info?.protocolVersion, 4)
        XCTAssertEqual(info?.bound, true)

        // Status query 0x0003 -> the report arrives as 0x8006 and is acknowledged.
        let status = try await session.status(window: 0.05)
        XCTAssertEqual(status, reportDataPoints)
        let acked = await waitUntil { device.sentCodes.last == .receiveDPV4 }
        XCTAssertTrue(acked)
        let ack = try XCTUnwrap(device.messages.last)
        XCTAssertEqual(hexString(ack.payload), reports["ackHex"] as? String)
        XCTAssertEqual(ack.responseTo, device.lastDeviceSeq, "the ack answers the report")

        // 0x0027 write: confirmed by the device's own acknowledgement.
        let confirmed = try await session.set([TuyaBLEDataPoint(id: 1, value: .bool(false)), TuyaBLEDataPoint(id: 6, value: .enum(1))])
        XCTAssertEqual(confirmed.map(\.id), [1, 6])
        let sent = try XCTUnwrap(device.messages.last { $0.code == .sendDPsV4 })
        XCTAssertEqual(sent.payload.first, 0, "write version 0")
        XCTAssertEqual(Array(sent.payload.dropFirst(5)), [1, 1, 0, 1, 0, 6, 4, 0, 1, 1])
        XCTAssertTrue(device.fragmentsWritten.allSatisfy { $0.count <= TuyaBLEWire.fragmentSize })
        await session.disconnect()
        XCTAssertTrue(device.disconnected)
    }

    func testBoundCheckBlocksPairing() async {
        let device = makeDevice(bound: false)
        do {
            _ = try await connect(device)
            XCTFail("an unbound device must not be paired")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .deviceNotBound)
        }
        XCTAssertEqual(device.sentCodes, [.deviceInfo], "no pair request was sent")
        XCTAssertTrue(device.disconnected)
    }

    func testPairResultTwoAndZeroAreAcceptedOthersRejected() async throws {
        let bonded = makeDevice()
        bonded.pairResult = 2
        let (session, _) = try await connect(bonded)
        await session.disconnect()
        let rejecting = makeDevice()
        rejecting.pairResult = 1
        do {
            _ = try await connect(rejecting)
            XCTFail("expected pairRejected")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .pairRejected(1))
        }
    }

    func testDeviceInfoMarkerAndCapacityAreParameters() async throws {
        let app = makeDevice()
        let (session, _) = try await connect(app, handshake: TuyaBLEHandshake(deviceInfoMarker: 0x20, deviceInfoCapacity: 0xF3))
        XCTAssertEqual(app.messages[0].payload, [0x00, 0xF3])
        XCTAssertEqual(app.frameVersions, [2, 4], "only the device-info frame carries the parameter marker")
        await session.disconnect()

        let defaults = makeDevice()
        let (second, _) = try await connect(defaults)
        XCTAssertEqual(defaults.frameVersions.first, 4)
        await second.disconnect()

        let bad = makeDevice()
        do {
            _ = try await connect(bad, handshake: TuyaBLEHandshake(deviceInfoMarker: 0x41))
            XCTFail("a marker with a low nibble must be rejected")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .invalidValue("device-info marker"))
        }
        XCTAssertEqual(bad.sentCodes, [])
    }

    func testClassicKeysAreUsedWithoutASecKeyOrWhenTheAdvertLacksV2() async throws {
        // No secKey: protocol 4 with flags 4/5.
        let plain = makeDevice(security: .classic)
        let (first, _) = try await connect(plain, credentials: vectors.credentials, advert: "classic")
        XCTAssertEqual(plain.sentCodes, [.deviceInfo, .pair])
        await first.disconnect()
        // A secKey, but the advert says the firmware does not support Security V2: classic again.
        let notSupported = makeDevice(security: .classic)
        let (second, _) = try await connect(notSupported, advert: "classic")
        XCTAssertEqual(notSupported.sentCodes, [.deviceInfo, .pair])
        await second.disconnect()
    }

    func testSessionSendsFlag14WhenSecurityV2IsInUse() async {
        // The device only speaks classic: it cannot open a flag 14 frame, which proves the flag.
        let device = makeDevice(security: .classic)
        do {
            _ = try await connect(device)
            XCTFail("expected the classic device to reject flag 14")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .unsupportedSecurityFlag(14))
        }
    }

    func testProtocol3IgnoresTheSecKey() async throws {
        let vector = vectors.dict("adverts")["bound"] as! [String: Any]
        let device = FakeDevice(credentials: vectors.credentials, infoPayload: vectors.dict("deviceInfoReply").bytes("payloadHex"),
                                srand: vectors.srand)
        let transport = FakeTransport(reports: [advertReport(id: peripheral, vector)], device: device)
        let session = try await TuyaBLESession.connect(credentials: v2Credentials, transport: transport, config: config())
        XCTAssertEqual(transport.protocolsRequested, [3])
        XCTAssertEqual(device.sentCodes, [.deviceInfo, .pair])
        XCTAssertEqual(device.messages[0].payload, [], "protocol 3 keeps the empty device-info payload")
        XCTAssertEqual(device.frameVersions, [3, 3])
        await session.disconnect()
    }

    func testPeripheralIdWithAnExplicitProtocolSkipsTheAdvertSearch() async throws {
        let device = makeDevice()
        let transport = FakeTransport(reports: [], device: device)
        let session = try await TuyaBLESession.connect(credentials: v2Credentials, transport: transport, config: config(),
                                                       peripheralID: "known", protocolVersion: 4)
        XCTAssertEqual(transport.protocolsRequested, [4])
        XCTAssertEqual(device.sentCodes, [.deviceInfo, .pair])
        await session.disconnect()
        do {
            _ = try await TuyaBLESession.connect(credentials: v2Credentials, transport: transport, config: config(),
                                                 peripheralID: "known", protocolVersion: 5)
            XCTFail("protocol 5 is unsupported")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .unsupportedProtocol(5))
        }
    }

    func testIncompleteAdvertIsNotMatchedYet() async {
        let device = makeDevice()
        let service = hex((v4["adverts"] as! [String: Any])["incompleteServiceDataHex"] as! String)
        let incomplete = TuyaBLEAdvertReport(peripheralID: peripheral, rssi: -60,
                                             advertisement: TuyaBLEAdvertisement(serviceData: ["FD50": service]))
        let transport = FakeTransport(reports: [incomplete], device: device)
        do {
            _ = try await TuyaBLESession.connect(credentials: v2Credentials, transport: transport, config: config())
            XCTFail("an advert without its scan response cannot be matched to a uuid")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .deviceNotFound)
        }
    }

    // MARK: - Reports

    func testTimedReportIsAckedWithItsOwnCode() async throws {
        let device = makeDevice()
        let (session, _) = try await connect(device)
        device.push(.receiveTimeDPV4, reports.bytes("report8007Hex"))
        let stored = await waitUntil { await session.dataPoints == self.reportDataPoints }
        XCTAssertTrue(stored)
        let acked = await waitUntil { device.sentCodes.contains(.receiveTimeDPV4) }
        XCTAssertTrue(acked)
        XCTAssertEqual(hexString(device.messages.last?.payload ?? []), reports["ackHex"] as? String)
        await session.disconnect()
    }

    func testNoAckBitAndMalformedReportsAreNeverAcknowledged() async throws {
        let device = makeDevice()
        let (session, _) = try await connect(device)
        // A malformed report first (version 1): nothing stored, nothing sent.
        var bad = reports.bytes("report8006Hex"); bad[0] = 1
        device.push(.receiveDPV4, bad)
        // Then a report that asks for no acknowledgement: stored, not acked.
        device.push(.receiveDPV4, reports.bytes("report8006NoAckHex"))
        let stored = await waitUntil { await session.dataPoints == self.reportDataPoints }
        XCTAssertTrue(stored)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(device.sentCodes, [.deviceInfo, .pair], "no acknowledgement of either report")
        await session.disconnect()
    }

    func testWidthViolationLeavesTheStateUntouched() async throws {
        let device = makeDevice()
        let (session, _) = try await connect(device)
        // A good entry followed by a bool of two bytes: the whole report is rejected.
        device.push(.receiveDPV4, reports.bytes("headerHex") + [1, 1, 0, 1, 1, 2, 1, 0, 2, 0, 1])
        try await Task.sleep(nanoseconds: 100_000_000)
        let known = await session.dataPoints
        XCTAssertTrue(known.isEmpty)
        XCTAssertEqual(device.sentCodes, [.deviceInfo, .pair])
        await session.disconnect()
    }

    func testStatusToleratesFirmwareThatNeverAnswersTheQuery() async throws {
        let device = makeDevice()
        device.answersStatus = false
        device.statusReportPayload = reports.bytes("report8006Hex")
        let (session, _) = try await connect(device, response: 0.3)
        let status = try await session.status(window: 0.05)
        XCTAssertEqual(status, reportDataPoints)
        await session.disconnect()
    }

    // MARK: - Writes

    func testWriteFailsOnANonZeroResultAndOnABadEcho() async throws {
        let rejecting = makeDevice()
        rejecting.writeResult = 3
        let (first, _) = try await connect(rejecting)
        do {
            _ = try await first.set([TuyaBLEDataPoint(id: 1, value: .bool(true))])
            XCTFail("a non-zero result must fail the write")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .writeRejected(3))
        }
        await first.disconnect()

        let echoing = makeDevice()
        echoing.corruptWriteEcho = true
        let (second, _) = try await connect(echoing)
        do {
            _ = try await second.set([TuyaBLEDataPoint(id: 1, value: .bool(true))])
            XCTFail("a response that does not echo the header must fail the write")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .badFrame("v4 write header echo"))
        }
        await second.disconnect()
    }

    func testWriteWithoutAResponseIsSentNotConfirmed() async throws {
        let device = makeDevice()
        let (session, _) = try await connect(device, response: 0.3)
        device.mute = true
        let written = LockedFlag()
        do {
            _ = try await session.set([TuyaBLEDataPoint(id: 1, value: .bool(true))],
                                      hooks: TuyaBLEWriteHooks(claim: { true }, written: { written.set() }))
            XCTFail("expected notConfirmed")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .notConfirmed, "unexpected \(error)")
        }
        XCTAssertTrue(written.value, "the write went out")
        await session.disconnect()
    }

    func testEnumTooWideForTheWireIsRejectedBeforeSending() async throws {
        let device = makeDevice()
        let (session, _) = try await connect(device)
        do {
            _ = try await session.set([TuyaBLEDataPoint(id: 6, value: .enum(300))])
            XCTFail("expected invalidValue")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .invalidValue("value width"))
        }
        XCTAssertEqual(device.sentCodes, [.deviceInfo, .pair])
        await session.disconnect()
    }
}
