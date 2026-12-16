import XCTest
@testable import TuyaBLE

/// Session flow against a scripted fake device (no radio).
final class TuyaBLESessionTests: XCTestCase {
    private let vectors = Vectors.shared
    private let matchingPeripheral = "peripheral-A"

    private func config(find: TimeInterval = 0.5, response: TimeInterval = 1, confirm: TimeInterval = 1) -> TuyaBLEConfig {
        let time = vectors.dict("time")
        let epoch = TimeInterval(time["epochSeconds"] as! Int)
        let zone = TimeZone(secondsFromGMT: time["zoneSeconds"] as! Int)!
        return TuyaBLEConfig(findTimeout: find, connectTimeout: 1, responseTimeout: response, confirmTimeout: confirm,
                             ivSource: fixedIV, now: { Date(timeIntervalSince1970: epoch) }, timeZone: { zone })
    }

    private func makeDevice(_ credentials: TuyaBLECredentials? = nil, info: [UInt8]? = nil) -> FakeDevice {
        FakeDevice(credentials: credentials ?? vectors.credentials,
                   infoPayload: info ?? vectors.dict("deviceInfoReply").bytes("payloadHex"), srand: vectors.srand)
    }

    private func makeTransport(_ device: FakeDevice) -> FakeTransport {
        let adverts = vectors.dict("adverts")
        // A neighbour advertising a different uuid comes first and must be skipped.
        var otherVector = adverts["bound"] as! [String: Any]
        var mfr = otherVector.bytes("manufacturerHex")
        mfr[mfr.count - 1] ^= 0x55
        otherVector["manufacturerHex"] = hexString(mfr)
        return FakeTransport(reports: [advertReport(id: "peripheral-other", otherVector),
                                       advertReport(id: matchingPeripheral, adverts["bound"] as! [String: Any])],
                             device: device)
    }

    private func connected(_ device: FakeDevice, config: TuyaBLEConfig? = nil) async throws -> (TuyaBLESession, FakeTransport) {
        let transport = makeTransport(device)
        let session = try await TuyaBLESession.connect(credentials: vectors.credentials, transport: transport,
                                                       config: config ?? self.config())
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

    // MARK: - Login, pair, status, set

    func testLoginPairStatusAndConfirmedSet() async throws {
        let device = makeDevice()
        device.initialState = [TuyaBLEDataPoint(id: 1, value: .bool(false)), TuyaBLEDataPoint(id: 3, value: .value(215))]
        let (session, transport) = try await connected(device)

        XCTAssertEqual(transport.connectedTo, [matchingPeripheral])
        XCTAssertEqual(device.messages.map(\.code), [.deviceInfo, .pair])
        XCTAssertEqual(device.messages.map(\.seq), [1, 2])
        // Not XCTAssertEqual: a failure would print the PAIR payload (key material) in the report.
        XCTAssertTrue(hexString(device.messages[1].payload) == vectors.dict("pairRequest")["payloadHex"] as? String,
                      "pair payload differs from the golden vector")
        let info = await session.deviceInfo
        XCTAssertEqual(info?.protocolVersion, 3)
        XCTAssertEqual(info?.bound, true)

        let status = try await session.status(window: 0.05)
        XCTAssertEqual(status, device.initialState)

        let confirmed = try await session.set([TuyaBLEDataPoint(id: 1, value: .bool(true))])
        XCTAssertEqual(confirmed, [TuyaBLEDataPoint(id: 1, value: .bool(true))])
        let known = await session.dataPoints
        XCTAssertEqual(known.first { $0.id == 1 }?.value, .bool(true))
        let sent = device.messages.last { $0.code == .sendDPs }
        XCTAssertEqual(hexString(sent?.payload ?? []), "01010101")

        XCTAssertTrue(device.fragmentsWritten.allSatisfy { $0.count <= TuyaBLEWire.fragmentSize })
        await session.disconnect()
        XCTAssertTrue(device.disconnected)
    }

    func testSetAcceptsReportThatBeatsTheAck() async throws {
        let device = makeDevice()
        device.setBehavior = .echoBeforeAck
        let (session, _) = try await connected(device)
        let confirmed = try await session.set([TuyaBLEDataPoint(id: 6, value: .enum(2))])
        XCTAssertEqual(confirmed, [TuyaBLEDataPoint(id: 6, value: .enum(2))])
        await session.disconnect()
    }

    func testSetTimesOutWhenTheDeviceOnlyAcks() async throws {
        let device = makeDevice()
        device.setBehavior = .ackOnly
        let (session, _) = try await connected(device, config: config(confirm: 0.2))
        do {
            _ = try await session.set([TuyaBLEDataPoint(id: 1, value: .bool(true))])
            XCTFail("expected notConfirmed: an ack is not a confirmation")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .notConfirmed, "the frames went out, only the report is missing")
        }
        await session.disconnect()
    }

    func testSetFailsWhenTheLinkDropsWhileWaiting() async throws {
        let device = makeDevice()
        device.setBehavior = .ackOnly
        let (session, _) = try await connected(device, config: config(confirm: 5))
        Task { try? await Task.sleep(nanoseconds: 100_000_000); device.drop() }
        do {
            _ = try await session.set([TuyaBLEDataPoint(id: 1, value: .bool(true))])
            XCTFail("expected a disconnect error")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .disconnected)
        }
    }

    // MARK: - Lost writes and closing transports

    func testWriteThatNeverCompletesTimesOutAndClosesTheSession() async throws {
        let device = makeDevice()
        let (session, _) = try await connected(device, config: config(response: 0.2))
        device.stallWrites = true
        let started = Date()
        do {
            _ = try await session.status(window: 0)
            XCTFail("expected the stalled write to time out")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .timeout("write"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        // The stuck link was dropped, so later calls fail fast instead of queueing behind the lost write.
        XCTAssertTrue(device.disconnected)
        do {
            _ = try await session.set([TuyaBLEDataPoint(id: 1, value: .bool(true))])
            XCTFail("expected disconnected")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .disconnected)
        }
    }

    func testTransportClosingDuringAStalledWriteFailsTheRequest() async throws {
        let device = makeDevice()
        let (session, _) = try await connected(device, config: config(response: 5))
        device.stallWrites = true
        Task { try? await Task.sleep(nanoseconds: 100_000_000); device.drop() }
        do {
            _ = try await session.status(window: 0)
            XCTFail("expected disconnected")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .disconnected)
        }
    }

    func testTransportClosingWhileWaitingForAReplyFailsTheRequest() async throws {
        let device = makeDevice()
        let (session, _) = try await connected(device, config: config(response: 5))
        device.mute = true
        Task { try? await Task.sleep(nanoseconds: 100_000_000); device.drop() }
        let started = Date()
        do {
            _ = try await session.status(window: 0)
            XCTFail("expected disconnected")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .disconnected)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testInvalidDurationsAreRejectedInsteadOfTrapping() async throws {
        for bad in [TimeInterval.infinity, .nan, TuyaBLETimeout.maxSeconds * 2] {
            XCTAssertThrowsError(try TuyaBLETimeout.nanoseconds(bad))
        }
        XCTAssertEqual(try TuyaBLETimeout.nanoseconds(-1), 0)
        var bad = config()
        bad.confirmTimeout = .infinity
        do {
            _ = try await TuyaBLESession.connect(credentials: vectors.credentials, transport: makeTransport(makeDevice()), config: bad)
            XCTFail("expected invalidValue")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .invalidValue("duration"))
        }
        let (session, _) = try await connected(makeDevice())
        do {
            _ = try await session.status(window: .nan)
            XCTFail("expected invalidValue")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .invalidValue("duration"))
        }
        await session.disconnect()
    }

    func testDumpingALiveSessionShowsNoKeyMaterial() async throws {
        let (session, _) = try await connected(makeDevice())
        var dumped = ""
        dump(session, to: &dumped)
        let secrets = [vectors.credentials.localKey, vectors.string("loginKeyHex"), vectors.string("sessionKeyHex"),
                       "\(Array(vectors.credentials.localKey.utf8))"]
        for secret in secrets { XCTAssertFalse(dumped.contains(secret)) }
        await session.disconnect()
    }

    func testOversizedPayloadIsRejectedNotTrapped() async throws {
        let keys = deviceSideKeys(vectors.credentials, srand: vectors.srand)
        let atLimit = TuyaBLEMessage(seq: 1, responseTo: 0, code: .sendDPs, payload: [UInt8](repeating: 1, count: TuyaBLEWire.maxPayloadLength))
        let sealed = try TuyaBLEMessageCodec.seal(atLimit, keys: keys, iv: fixedIV())
        XCTAssertEqual(sealed.count, TuyaBLEWire.maxBodyLength)
        let over = TuyaBLEMessage(seq: 1, responseTo: 0, code: .sendDPs, payload: [UInt8](repeating: 1, count: TuyaBLEWire.maxPayloadLength + 1))
        XCTAssertThrowsError(try TuyaBLEMessageCodec.seal(over, keys: keys, iv: fixedIV())) {
            XCTAssertEqual($0 as? TuyaBLEError, .invalidValue("payload length"))
        }
    }

    // MARK: - Failure paths during connect

    func testDeviceNotFoundWhenNoAdvertMatchesTheUUID() async {
        let device = makeDevice()
        let credentials = TuyaBLECredentials(deviceID: "0123456789abcdef", localKey: "abcdefghijklmnop", uuid: "someoneelse00000")
        do {
            _ = try await TuyaBLESession.connect(credentials: credentials, transport: makeTransport(device), config: config(find: 0.2))
            XCTFail("expected deviceNotFound")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .deviceNotFound)
        }
    }

    func testIncompleteCredentialsAreRejectedBeforeAnyRadioUse() async {
        let device = makeDevice()
        let transport = makeTransport(device)
        do {
            _ = try await TuyaBLESession.connect(credentials: TuyaBLECredentials(deviceID: "a", localKey: "abc", uuid: "u"),
                                                 transport: transport, config: config())
            XCTFail("expected invalidCredentials")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .invalidCredentials)
            XCTAssertTrue(transport.connectedTo.isEmpty)
        }
    }

    func testPairRejectedAndAlreadyPaired() async throws {
        let rejecting = makeDevice()
        rejecting.pairResult = 1
        do {
            _ = try await connected(rejecting)
            XCTFail("expected pairRejected")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .pairRejected(1))
            XCTAssertTrue(rejecting.disconnected)
        }
        let already = makeDevice()
        already.pairResult = 2 // "already paired" counts as success
        let (session, _) = try await connected(already)
        await session.disconnect()
    }

    func testOtherProtocolVersionStopsBeforePairing() async {
        var info = vectors.dict("deviceInfoReply").bytes("payloadHex")
        info[2] = 4
        let device = makeDevice(info: info)
        do {
            _ = try await connected(device)
            XCTFail("expected unsupportedProtocol")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .unsupportedProtocol(4))
            XCTAssertEqual(device.messages.map(\.code), [.deviceInfo])
        }
    }

    func testDeviceWithADifferentKeyFailsWithATypedErrorNotATimeout() async {
        let other = TuyaBLECredentials(deviceID: "0123456789abcdef", localKey: "zyxwvutsrqponmlk", uuid: vectors.string("uuid"))
        do {
            _ = try await connected(makeDevice(other))
            XCTFail("expected a failure")
        } catch {
            let typed = error as? TuyaBLEError
            XCTAssertTrue(typed == .crcMismatch || typed == .badFrame("payload length") || typed == .badFrame("short message"),
                          "unexpected error \(error)")
        }
    }

    // MARK: - Reports, acks, time

    func testReportsAreAckedWithTheDeviceSequenceNumber() async throws {
        let device = makeDevice()
        let (session, _) = try await connected(device)

        device.push(.receiveDP, try TuyaBLEDPCodec.encode([TuyaBLEDataPoint(id: 3, value: .value(190))]))
        let reportSeq = device.lastDeviceSeq
        let heard = await waitUntil { await session.dataPoints.contains { $0.id == 3 } }
        XCTAssertTrue(heard)
        let acked = await waitUntil { device.messages.contains { $0.code == .receiveDP && $0.responseTo == reportSeq } }
        XCTAssertTrue(acked)
        XCTAssertEqual(device.messages.last { $0.code == .receiveDP }?.payload, [])

        // Signed report 0x8004: [seq:2][flags:1][dps]; the ack echoes seq and flags then 0.
        device.push(.receiveSignDP, [0x00, 0x05, 0x02] + (try TuyaBLEDPCodec.encode([TuyaBLEDataPoint(id: 4, value: .bool(true))])))
        let signSeq = device.lastDeviceSeq
        let signed = await waitUntil { await session.dataPoints.contains { $0.id == 4 } }
        XCTAssertTrue(signed)
        let signAck = await waitUntil { device.messages.contains { $0.code == .receiveSignDP && $0.responseTo == signSeq } }
        XCTAssertTrue(signAck)
        XCTAssertEqual(device.messages.last { $0.code == .receiveSignDP }?.payload, [0x00, 0x05, 0x02, 0x00])
        await session.disconnect()
    }

    func testTimeRequestsAreAnsweredLikeHaTuyaBLE() async throws {
        let device = makeDevice()
        let (session, _) = try await connected(device)
        let time = vectors.dict("time")

        device.push(.receiveTime2Request, [])
        let time2 = await waitUntil { device.messages.contains { $0.code == .receiveTime2Request } }
        XCTAssertTrue(time2)
        XCTAssertEqual(hexString(device.messages.last { $0.code == .receiveTime2Request }?.payload ?? []), time["time2Hex"] as? String)

        device.push(.receiveTime1Request, [])
        let time1 = await waitUntil { device.messages.contains { $0.code == .receiveTime1Request } }
        XCTAssertTrue(time1)
        XCTAssertEqual(hexString(device.messages.last { $0.code == .receiveTime1Request }?.payload ?? []), time["time1Hex"] as? String)
        await session.disconnect()
    }

    func testMalformedReportIsDroppedWithoutKillingTheSession() async throws {
        let device = makeDevice()
        let (session, _) = try await connected(device)
        device.push(.receiveDP, [1, 4, 9, 0]) // declares 9 bytes, has 1
        try await Task.sleep(nanoseconds: 50_000_000)
        let dataPoints = await session.dataPoints
        XCTAssertTrue(dataPoints.isEmpty)
        let status = try await session.status(window: 0)
        XCTAssertTrue(status.isEmpty)
        await session.disconnect()
    }
}
