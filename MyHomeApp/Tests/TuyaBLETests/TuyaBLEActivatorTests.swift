import XCTest
@testable import TuyaBLE

/// The three activation stages against a scripted unbound device, a fake cloud and a fake key store.
final class TuyaBLEActivatorTests: XCTestCase {
    private typealias F = ActivationFixture
    private let vectors = Vectors.shared

    private struct Rig {
        let recorder: OrderRecorder
        let cloud: FakeActivationCloud
        let store: FakeKeyStore
        let devices: [ActivationDevice]
        let verifyDevice: FakeDevice
        let transport: ActivationTransport
        let log: TuyaBLEActivationLog
        let activator: TuyaBLEActivator
        let events: EventBox
    }

    final class EventBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [TuyaBLEActivationEvent] = []
        func add(_ event: TuyaBLEActivationEvent) { lock.lock(); items.append(event); lock.unlock() }
        var all: [TuyaBLEActivationEvent] { lock.lock(); defer { lock.unlock() }; return items }
    }

    /// `deviceCount` is how many 11/12 links the flow connects before the normal login (one per stage that connects).
    private func makeRig(deviceCount: Int = 1, wrongReplyKey: Bool = false, customize: (ActivationDevice) -> Void = { _ in },
                         config: TuyaBLEActivationConfig = F.config,
                         securityV2Supported: Bool? = true) throws -> Rig {
        let recorder = OrderRecorder()
        let devices = try (0..<deviceCount).map { _ in try ActivationDevice(recorder: recorder, wrongReplyKey: wrongReplyKey) }
        devices.forEach(customize)
        let v4 = vectors.json["v4"] as! [String: Any]
        let credentials = TuyaBLECredentials(deviceID: F.devID, localKey: F.localKey, uuid: F.uuid, secKey: F.secKey)
        let verifyDevice = FakeDevice(credentials: credentials,
                                      infoPayload: (v4["deviceInfoReply"] as! [String: Any]).bytes("payloadHex"),
                                      srand: vectors.srand, security: .v2)
        verifyDevice.headerVersion = 4
        let advert = (v4["adverts"] as! [String: Any])["unboundV2Supported"] as! [String: Any]
        let transport = ActivationTransport(links: devices + [verifyDevice],
                                            reports: [v4AdvertReport(id: F.peripheral, advert)])
        let cloud = FakeActivationCloud(recorder: recorder)
        let store = FakeKeyStore(recorder: recorder)
        let log = TuyaBLEActivationLog()
        let events = EventBox()
        let target = TuyaBLEActivationTarget(peripheralID: F.peripheral, uuid: F.uuid, securityV2Supported: securityV2Supported)
        let activator = TuyaBLEActivator(target: target, homeID: "home-1", cloud: cloud, keyStore: store, transport: transport,
                                         config: config, log: log, onEvent: { events.add($0) }, ivSource: fixedIV,
                                         timeZone: { TimeZone(secondsFromGMT: 8 * 3600)! })
        return Rig(recorder: recorder, cloud: cloud, store: store, devices: devices, verifyDevice: verifyDevice,
                   transport: transport, log: log, activator: activator, events: events)
    }

    // MARK: Stage 1

    func testCheckReadsDeviceInfoOnlyAndDisconnects() async throws {
        let rig = try makeRig()
        let check = try await rig.activator.check()
        XCTAssertTrue(check.decryptOK)
        XCTAssertTrue(check.canAdd)
        XCTAssertEqual(check.info?.protocolText, "4.8")
        XCTAssertEqual(rig.devices[0].sentCodes, [.deviceInfo], "stage 1 sends no PAIR and nothing else")
        XCTAssertTrue(rig.devices[0].disconnected)
        XCTAssertEqual(rig.recorder.all, ["cloud:token", "cloud:authKey"])
        XCTAssertEqual(rig.cloud.tokenTimeZones, ["+08:00"])
        XCTAssertEqual(rig.devices[0].messages[0].payload, [0x00, 0x14], "same announced capacity as the normal session")
        let phase = await rig.activator.phase
        XCTAssertEqual(phase, .checked)
    }

    func testReleaseIsRefusedOnceTheCloudRecordExists() async throws {
        let rig = try makeRig(deviceCount: 2)
        _ = try await rig.activator.check()
        try await rig.activator.addToHome()
        do {
            _ = try await rig.activator.release()
            XCTFail("release must be refused after add")
        } catch let error as TuyaBLEActivationError {
            XCTAssertEqual(error, .wrongOrder("release after add"))
        }
        XCTAssertFalse(rig.recorder.all.contains("cloud:resetKey"))
    }

    func testCheckReportsADecryptFailureAndRefusesStageTwo() async throws {
        let rig = try makeRig(deviceCount: 2, wrongReplyKey: true)
        let check = try await rig.activator.check()
        XCTAssertFalse(check.decryptOK)
        XCTAssertEqual(check.refusal, .decryptFailed)
        XCTAssertFalse(check.canAdd)
        XCTAssertTrue(rig.devices[0].disconnected)
        let phase = await rig.activator.phase
        XCTAssertEqual(phase, .idle)
        await assertRefused(rig, .decryptFailed)
    }

    func testCheckRefusesAFirmwareThatNeedsDeviceAuth() async throws {
        let rig = try makeRig(deviceCount: 2) { $0.infoPayload = F.infoPayload(flagByte: 0x22) }
        let check = try await rig.activator.check()
        XCTAssertEqual(check.refusal, .needsDeviceAuth)
        XCTAssertTrue(check.summaryLines.joined().contains("needAuth(bit1) true"))
        await assertRefused(rig, .needsDeviceAuth)
    }

    func testCheckRefusesADeviceBoundToAnEarlierId() async throws {
        let rig = try makeRig(deviceCount: 2) { $0.infoPayload = F.infoPayload(isBind: 1, oldDevID: "earlier-dev-id") }
        let check = try await rig.activator.check()
        XCTAssertEqual(check.refusal, .boundElsewhere)
        await assertRefused(rig, .boundElsewhere)
    }

    /// Stage 2 re-runs the gate on its own fresh DEVICE_INFO: it throws before PAIR and before any cloud record.
    private func assertRefused(_ rig: Rig, _ refusal: TuyaBLEActivationRefusal, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await rig.activator.addToHome()
            XCTFail("stage 2 must be refused", file: file, line: line)
        } catch let error as TuyaBLEActivationError {
            XCTAssertEqual(error, .refused(refusal), file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
        XCTAssertFalse(rig.recorder.all.contains("device:pair"), file: file, line: line)
        XCTAssertFalse(rig.recorder.all.contains("cloud:activate"), file: file, line: line)
        XCTAssertFalse(rig.recorder.all.contains("cloud:remove"), "nothing was created, nothing to remove", file: file, line: line)
    }

    // MARK: Stages 2 and 3

    func testWholeFlowOrderKeysStoredBeforeTheFirstChunkAndNormalLoginAtTheEnd() async throws {
        let rig = try makeRig(deviceCount: 2) { $0.chunkReplies = [1, 0] }
        _ = try await rig.activator.check()
        try await rig.activator.addToHome()
        XCTAssertEqual(rig.devices[1].sentCodes, [.deviceInfo, .pair, .fetchWifiInfo])
        let pairPayload = rig.devices[1].messages[1].payload
        XCTAssertEqual(pairPayload.count, 82, "default layout is the SDK one")
        let hasRecord = await rig.activator.hasRemovableRecord
        XCTAssertTrue(hasRecord)

        try await rig.activator.sendKeys()
        let chunks = rig.devices[1].messages.filter { $0.code == .sendActivateInfo }
        XCTAssertEqual(chunks.count, 2, "packetMaxSize 60 splits the JSON; the device answered 1 then 0")
        XCTAssertEqual(chunks[0].payload.prefix(1), [0x00])
        XCTAssertEqual(chunks[1].payload.prefix(1), [0x01])

        let order = rig.recorder.all
        let storeAt = try XCTUnwrap(order.firstIndex(of: "store"))
        let firstChunk = try XCTUnwrap(order.firstIndex(of: "device:chunk"))
        XCTAssertLessThan(storeAt, firstChunk, "keys are in the Keychain before anything is sent to the device")
        XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: "cloud:activate")), try XCTUnwrap(order.firstIndex(of: "cloud:saveMeta")))
        XCTAssertLessThan(try XCTUnwrap(order.lastIndex(of: "device:chunk")), try XCTUnwrap(order.firstIndex(of: "cloud:fetch")))
        XCTAssertFalse(order.contains("cloud:remove"))

        // The link carrying flags 11/12 is closed, and the normal flags 14/15 session ran.
        XCTAssertTrue(rig.devices[1].disconnected)
        XCTAssertEqual(rig.verifyDevice.sentCodes, [.deviceInfo, .pair])
        let phase = await rig.activator.phase
        XCTAssertEqual(phase, .verified)
        let delivered = await rig.activator.keysDelivered
        XCTAssertTrue(delivered)
        XCTAssertEqual(rig.store.stored, [F.devID])

        // The cloud request carried the code-26 facts, the cut token and the device's own auth key.
        let fields = Dictionary(uniqueKeysWithValues: rig.cloud.activateRequests[0].fields.map { ($0.key, $0.value) })
        XCTAssertEqual(fields["token"], .string("KENabcde"), "token[2..<10]")
        XCTAssertEqual(fields["productKey"], .string(F.productKey))
        XCTAssertEqual(fields["uuid"], .string(F.uuid))
        XCTAssertEqual(fields["encryptedAuthKey"], .string(String(TuyaBLEActivationFrames.hex(F.authKey).prefix(32))))
        XCTAssertEqual(fields["devAttribute"], .int(0x0102))
        XCTAssertEqual(fields["softVer"], .string("1.2.3"))
        XCTAssertEqual(fields["modules"], .string("[{\"softVer\":\"1.0.7\",\"otaChannel\":2,\"online\":true}]"))
        XCTAssertEqual(fields["options"], .string("{\"isFK\":true,\"otaChannel\":3,\"udf\":\"udf\"}"))
    }

    func testPairLayoutIsSelectableFromConfig() async throws {
        var config = F.config
        config.pairMarker = 5
        config.pairTrailerHex = "020001"
        let rig = try makeRig(config: config)
        try await rig.activator.addToHome()
        XCTAssertEqual(rig.devices[0].messages[1].payload.count, 85)
        XCTAssertEqual(Array(rig.devices[0].messages[1].payload[44..<46]), [0x00, 0x05])
    }

    func testStageTwoNeedsNoAdvertV2BitForMetaSave() async throws {
        let rig = try makeRig(securityV2Supported: false)
        try await rig.activator.addToHome()
        XCTAssertFalse(rig.recorder.all.contains("cloud:saveMeta"))
    }

    // MARK: Cleanup

    func testMetaSaveFailureRemovesTheRecordAndStopsBeforeCodeTwentySeven() async throws {
        let rig = try makeRig()
        rig.cloud.failSaveMeta = true
        do {
            try await rig.activator.addToHome()
            XCTFail("expected a failure")
        } catch let error as TuyaBLEActivationError {
            guard case .failed(let step, _) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(step, "saveMeta")
        }
        XCTAssertEqual(rig.cloud.removed, [F.devID])
        XCTAssertEqual(rig.store.discarded, [F.devID])
        XCTAssertTrue(rig.devices[0].disconnected)
        XCTAssertFalse(rig.recorder.all.contains("device:chunk"))
    }

    func testRelyCloudStopsAndCleansUp() async throws {
        let rig = try makeRig()
        rig.cloud.activateResult = F.activateResult(relyCloud: true)
        do {
            try await rig.activator.addToHome()
            XCTFail("expected relyCloud")
        } catch let error as TuyaBLEActivationError {
            XCTAssertEqual(error, .relyCloud)
        }
        XCTAssertEqual(rig.cloud.removed, [F.devID])
        XCTAssertFalse(rig.recorder.all.contains("cloud:saveMeta"))
    }

    func testAnErrorCodeInsideTheActivationAnswerFailsTheStage() async throws {
        let rig = try makeRig()
        rig.cloud.activateResult = F.activateResult(errorCode: "DEVICE_ALREADY_BIND")
        do {
            try await rig.activator.addToHome()
            XCTFail("expected a failure")
        } catch let error as TuyaBLEActivationError {
            guard case .failed(_, let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("DEVICE_ALREADY_BIND"))
        }
        XCTAssertTrue(rig.cloud.removed.isEmpty, "an error answer is not a record this app created: no reset of its devId")
        let hasRecord = await rig.activator.hasRemovableRecord
        XCTAssertFalse(hasRecord)
    }

    func testFailureBeforeAnyRecordHasNothingToRemove() async throws {
        let rig = try makeRig { $0.pairResult = 9 }
        do {
            try await rig.activator.addToHome()
            XCTFail("expected pair rejection")
        } catch {}
        XCTAssertFalse(rig.recorder.all.contains("cloud:activate"))
        XCTAssertTrue(rig.cloud.removed.isEmpty)
    }

    func testPairThatNeverAnswersTimesOutWithoutACloudRecord() async throws {
        var config = F.config
        config.responseTimeoutSeconds = 0.3
        let rig = try makeRig(customize: { $0.silentOnPair = true }, config: config)
        do {
            try await rig.activator.addToHome()
            XCTFail("expected a timeout")
        } catch {}
        XCTAssertTrue(rig.cloud.removed.isEmpty)
    }

    func testChunkRejectionIsBeforeTheAckSoTheRecordIsRemoved() async throws {
        let rig = try makeRig { $0.chunkReplies = [2] }
        try await rig.activator.addToHome()
        do {
            try await rig.activator.sendKeys()
            XCTFail("expected a rejection")
        } catch let error as TuyaBLEActivationError {
            XCTAssertEqual(error, .chunkRejected(2))
        }
        XCTAssertEqual(rig.cloud.removed, [F.devID])
        let hasRecord = await rig.activator.hasRemovableRecord
        XCTAssertFalse(hasRecord)
    }

    func testChunkTimeoutIsAmbiguousAndKeepsTheRecord() async throws {
        let rig = try makeRig { $0.chunkReplies = [nil] }
        try await rig.activator.addToHome()
        do {
            try await rig.activator.sendKeys()
            XCTFail("expected an ambiguous failure")
        } catch let error as TuyaBLEActivationError {
            guard case .keysAmbiguous = error else { return XCTFail("\(error)") }
        }
        XCTAssertTrue(rig.cloud.removed.isEmpty, "the device may hold the keys: never removed")
        let ambiguous = await rig.activator.keysAmbiguous
        XCTAssertTrue(ambiguous)
        let outcome = await rig.activator.removeRecord()
        XCTAssertTrue(outcome.contains("keysMayBeOnDevice"))
        XCTAssertTrue(rig.cloud.removed.isEmpty)
    }

    func testFailureAfterTheAckKeepsTheRecordAndVerifyCanBeRetried() async throws {
        let rig = try makeRig()
        rig.cloud.failFetch = true
        try await rig.activator.addToHome()
        do {
            try await rig.activator.sendKeys()
            XCTFail("expected the fetch to fail")
        } catch {}
        XCTAssertTrue(rig.cloud.removed.isEmpty, "code 27 was acknowledged: never removed")
        let delivered = await rig.activator.keysDelivered
        XCTAssertTrue(delivered)
        let outcome = await rig.activator.removeRecord()
        XCTAssertTrue(outcome.contains("keysDelivered"))

        rig.cloud.failFetch = false
        try await rig.activator.verify()
        let phase = await rig.activator.phase
        XCTAssertEqual(phase, .verified)
        XCTAssertEqual(rig.devices.flatMap(\.messages).filter { $0.code == .sendActivateInfo }.count, 1, "the device said done on the first chunk; keys were not sent again on retry")
    }

    func testRetryVerifyAfterAnAmbiguousChunkSucceedsWhenTheLoginWorks() async throws {
        let rig = try makeRig { $0.chunkReplies = [nil] }
        try await rig.activator.addToHome()
        do { try await rig.activator.sendKeys(); XCTFail("expected an ambiguous failure") } catch {}
        try await rig.activator.sendKeys()
        let delivered = await rig.activator.keysDelivered
        XCTAssertTrue(delivered)
        XCTAssertTrue(rig.cloud.removed.isEmpty)
    }

    func testKeyStoreFailureStopsBeforeAnythingIsSentAndKeepsTheRecord() async throws {
        let rig = try makeRig()
        rig.store.fail = true
        try await rig.activator.addToHome()
        do { try await rig.activator.sendKeys(); XCTFail("expected a failure") } catch {}
        XCTAssertFalse(rig.recorder.all.contains("device:chunk"))
        XCTAssertTrue(rig.cloud.removed.isEmpty, "nothing was sent; the user can retry or remove")
        let hasRecord = await rig.activator.hasRemovableRecord
        XCTAssertTrue(hasRecord)
        let outcome = await rig.activator.removeRecord()
        XCTAssertEqual(outcome, "removed")
    }

    func testWifiActiveSkipsTheKeySendAndNeverRemoves() async throws {
        let rig = try makeRig()
        rig.cloud.activateResult = F.activateResult(resultCode: "WIFI_ACTIVE")
        try await rig.activator.addToHome()
        let removable = await rig.activator.hasRemovableRecord
        XCTAssertFalse(removable, "a device activated over Wi-Fi is never reset")
        try await rig.activator.sendKeys()
        XCTAssertFalse(rig.recorder.all.contains("device:chunk"))
        XCTAssertFalse(rig.recorder.all.contains("store"))
        XCTAssertTrue(rig.cloud.removed.isEmpty)
        XCTAssertTrue(rig.log.text.contains("already activated"))
    }

    func testACancelledStageAfterTheRecordExistsStillRemovesIt() async throws {
        let rig = try makeRig()
        rig.cloud.suspendInSaveMeta = true
        let task = Task { try await rig.activator.addToHome() }
        // Wait until the stage sits inside the meta save: the record exists, the task is then cancelled.
        let deadline = Date().addingTimeInterval(5)
        while !rig.recorder.all.contains("cloud:saveMeta"), Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(rig.recorder.all.contains("cloud:saveMeta"))
        task.cancel()
        do { try await task.value; XCTFail("expected the cancelled stage to fail") } catch {}
        XCTAssertEqual(rig.cloud.removed, [F.devID], "the cleanup runs outside the cancelled task")
        XCTAssertTrue(rig.devices[0].disconnected)
    }

    func testAReplyUnderTheBoundSessionFlagOpensAndAcknowledges() async throws {
        let rig = try makeRig { $0.chunkReplyUnderBoundFlag = true }
        try await rig.activator.addToHome()
        try await rig.activator.sendKeys()
        let delivered = await rig.activator.keysDelivered
        XCTAssertTrue(delivered, "flag 15 replies open once the bound keys are prepared before code 27")
        XCTAssertTrue(rig.cloud.removed.isEmpty)
    }

    func testOutOfOrderStagesAreRefused() async throws {
        let rig = try makeRig()
        do { try await rig.activator.sendKeys(); XCTFail("no record yet") } catch let error as TuyaBLEActivationError {
            XCTAssertEqual(error, .wrongOrder("send keys"))
        }
        try await rig.activator.addToHome()
        do { try await rig.activator.addToHome(); XCTFail("only once") } catch let error as TuyaBLEActivationError {
            XCTAssertEqual(error, .wrongOrder("add"))
        }
    }

    // MARK: Log

    func testLogAndEventsNeverHoldKeyMaterial() async throws {
        let rig = try makeRig(deviceCount: 2) { $0.chunkReplies = [1, 0] }
        rig.cloud.failFetch = true
        _ = try await rig.activator.check()
        try await rig.activator.addToHome()
        do { try await rig.activator.sendKeys() } catch {}
        rig.cloud.failFetch = false
        try await rig.activator.verify()

        let text = rig.log.text
        XCTAssertTrue(text.contains("api.createToken"), "API names are logged")
        XCTAssertTrue(text.contains("resultCode BLE_ACTIVE"))
        XCTAssertTrue(text.contains("flag byte 0x20"))
        let secrets: [String] = [
            F.token, "KENabcde", F.localKey, F.secKey,
            TuyaBLEActivationFrames.hex(F.key11), TuyaBLEActivationFrames.hex(F.key11).uppercased(),
            TuyaBLEActivationFrames.hex(F.iv), TuyaBLEActivationFrames.hex(F.srand), TuyaBLEActivationFrames.hex(F.authKey),
            String(TuyaBLEActivationFrames.hex(F.authKey).prefix(32)),
            Data(F.srand).base64EncodedString(), Data(F.authKey).base64EncodedString()
        ]
        let shown = rig.events.all.map { "\($0)" }.joined(separator: "\n")
        for secret in secrets {
            XCTAssertFalse(text.contains(secret), "log leaks \(secret.prefix(4))...")
            XCTAssertFalse(shown.contains(secret), "events leak \(secret.prefix(4))...")
        }
    }

    func testAForeignErrorThatQuotesASecretIsScrubbed() async throws {
        let rig = try makeRig()
        rig.cloud.failActivate = FakeCloudFailure(detail: "rejected \(F.token) and \(F.localKey)")
        do {
            try await rig.activator.addToHome()
            XCTFail("expected a failure")
        } catch let error as TuyaBLEActivationError {
            guard case .failed(_, let reason) = error else { return XCTFail("\(error)") }
            XCTAssertFalse(reason.contains(F.token))
            XCTAssertTrue(reason.contains(TuyaBLEActivationLog.redaction))
        }
        XCTAssertFalse(rig.log.text.contains(F.token))
    }

    func testLogScrubsHexInEitherCaseAndBase64() {
        let log = TuyaBLEActivationLog()
        let secret: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x03, 0x04]
        log.register(secret: secret)
        log.add("hex \(TuyaBLEActivationFrames.hex(secret)) upper \(TuyaBLEActivationFrames.hex(secret).uppercased()) b64 \(Data(secret).base64EncodedString())")
        XCTAssertFalse(log.text.contains("deadbeef"))
        XCTAssertFalse(log.text.lowercased().contains("deadbeef"))
        XCTAssertFalse(log.text.contains(Data(secret).base64EncodedString()))
        XCTAssertEqual(log.text.components(separatedBy: TuyaBLEActivationLog.redaction).count - 1, 3)
    }

    func testEventsReportEveryStep() async throws {
        let rig = try makeRig()
        _ = try await rig.activator.check()
        let done = rig.events.all.filter { $0.status == .done(nil) }.map(\.step)
        XCTAssertEqual(done, [.token, .authKey, .find, .connect, .deviceInfo])
    }
}
