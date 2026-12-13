import XCTest
@testable import TuyaBLE

/// The release stage (code 20): the frame, the stage against a scripted device and a fake cloud,
/// and that no key reaches the log. All ids and keys are fake.
final class TuyaBLEReleaseTests: XCTestCase {
    private typealias F = ActivationFixture

    private struct Rig {
        let recorder: OrderRecorder
        let cloud: FakeActivationCloud
        let device: ReleaseDevice
        let transport: ActivationTransport
        let log: TuyaBLEActivationLog
        let activator: TuyaBLEActivator
    }

    private func makeRig(behaviour: ReleaseDevice.Behaviour = .replyStatus(0), enabled: Bool? = true,
                         productBytes: [UInt8]? = F.productBytes, withAdvert: Bool = true) throws -> Rig {
        let recorder = OrderRecorder()
        let device = try ReleaseDevice(behaviour: behaviour)
        let v4 = Vectors.shared.json["v4"] as! [String: Any]
        let advert = (v4["adverts"] as! [String: Any])["unboundV2Supported"] as! [String: Any]
        let transport = ActivationTransport(links: [device], reports: withAdvert ? [v4AdvertReport(id: F.peripheral, advert)] : [])
        let cloud = FakeActivationCloud(recorder: recorder)
        let log = TuyaBLEActivationLog()
        var config = F.config
        config.responseTimeoutSeconds = 0.3
        config.findTimeoutSeconds = 0.3
        let target = TuyaBLEActivationTarget(peripheralID: F.peripheral, uuid: F.uuid, securityV2Supported: true,
                                             securityV2Enabled: enabled, productIDRaw: productBytes)
        let activator = TuyaBLEActivator(target: target, homeID: "home-1", cloud: cloud,
                                         keyStore: FakeKeyStore(recorder: recorder), transport: transport,
                                         config: config, log: log, ivSource: fixedIV)
        return Rig(recorder: recorder, cloud: cloud, device: device, transport: transport, log: log, activator: activator)
    }

    // MARK: Frame

    func testReleaseFrameSealsWithFlag16AndTheFixedIVAndRoundTrips() throws {
        let keys = try TuyaBLEKeys(releaseKey: F.resetKey, iv: F.resetRandom, flag: TuyaBLEWire.securityFlagRelease)
        let message = TuyaBLEMessage(seq: 1, responseTo: 0, code: .release, payload: [])
        // A different IV is offered: the fixed one wins, as for the activation login.
        let body = try TuyaBLEMessageCodec.seal(message, keys: keys, iv: [UInt8](repeating: 9, count: 16))
        XCTAssertEqual(body[0], 16)
        XCTAssertEqual(Array(body[1...16]), F.resetRandom)
        XCTAssertEqual(body.count, 1 + 16 + 16, "12-byte header + CRC16 zero-padded to one block")
        XCTAssertEqual(try TuyaBLEMessageCodec.open(body, keys: keys), message)
        XCTAssertEqual(TuyaBLECode.release.rawValue, 20)
    }

    func testAnyReplyFlagOpensWithTheReleaseKeyAndABadKeySizeIsRefused() throws {
        let keys = try TuyaBLEKeys(releaseKey: F.resetKey, iv: F.resetRandom, flag: TuyaBLEWire.securityFlagRelease)
        let body = try TuyaBLEMessageCodec.seal(TuyaBLEMessage(seq: 1, responseTo: 0, code: .release, payload: []), keys: keys, iv: F.iv)
        var other = body
        other[0] = 77
        XCTAssertEqual(try TuyaBLEMessageCodec.open(other, keys: keys).code, .release, "the SDK opens a reply with the release key whatever its flag")
        XCTAssertThrowsError(try TuyaBLEKeys(releaseKey: [1, 2, 3], iv: F.iv, flag: 16))
    }

    func testReleaseDoesNotChangeTheActivationSealing() throws {
        let keys = try TuyaBLEKeys(activationKey: F.key11, fixedIV: F.iv)
        let body = try TuyaBLEMessageCodec.seal(TuyaBLEMessage(seq: 1, responseTo: 0, code: .deviceInfo, payload: [0, 20]), keys: keys, iv: F.iv)
        XCTAssertEqual(body[0], TuyaBLEWire.securityFlagActivationInfo)
        var other = body
        other[0] = 77
        XCTAssertThrowsError(try TuyaBLEMessageCodec.open(other, keys: keys))
    }

    // MARK: Stage

    func testHappyPathAsksTheCloudThenWritesOneCode20FrameAndConfirms() async throws {
        let rig = try makeRig()
        let outcome = try await rig.activator.release()
        XCTAssertEqual(outcome, .confirmed)
        XCTAssertEqual(rig.recorder.all, ["cloud:bindStatus", "cloud:resetKey"])
        XCTAssertEqual(rig.cloud.resetKeyRequests.count, 1)
        XCTAssertEqual(rig.cloud.resetKeyRequests[0].uuid, F.uuid)
        XCTAssertEqual(rig.cloud.resetKeyRequests[0].mac, "")
        XCTAssertEqual(rig.cloud.resetKeyRequests[0].encryptedValue, "ABCD010F", "upper-case hex of the product bytes")
        XCTAssertEqual(rig.cloud.bindStatusRequests[0].encryptValue, "ABCD010F")
        XCTAssertEqual(rig.device.messages.count, 1)
        XCTAssertEqual(rig.device.messages[0].code, .release)
        XCTAssertEqual(rig.device.messages[0].payload, [])
        XCTAssertEqual(rig.device.messages[0].seq, 1)
        XCTAssertEqual(rig.device.messages[0].responseTo, 0)
        XCTAssertEqual(rig.device.flags, [16])
        XCTAssertEqual(rig.device.ivs, [F.resetRandom])
        XCTAssertEqual(rig.device.headerVersions, [2])
        XCTAssertTrue(rig.device.disconnected, "the link is closed after the answer")
        let phase = await rig.activator.phase
        XCTAssertEqual(phase, .idle)
        let check = await rig.activator.lastCheck
        XCTAssertNil(check, "a release makes the earlier Check stale")
    }

    func testANonZeroStatusIsARefusal() async throws {
        let rig = try makeRig(behaviour: .replyStatus(3))
        let outcome = try await rig.activator.release()
        XCTAssertEqual(outcome, .refused(3))
    }

    func testSilenceAfterTheWriteCountsAsSent() async throws {
        let rig = try makeRig(behaviour: .silent)
        let outcome = try await rig.activator.release()
        guard case .sent(let why) = outcome else { return XCTFail("expected sent, got \(outcome)") }
        XCTAssertTrue(why.contains("timeout") || why.lowercased().contains("timed"), why)
        XCTAssertEqual(rig.device.messages.count, 1)
        XCTAssertTrue(rig.device.disconnected)
    }

    func testADisconnectRightAfterTheWriteCountsAsSent() async throws {
        let rig = try makeRig(behaviour: .disconnectAfterWrite)
        let outcome = try await rig.activator.release()
        guard case .sent = outcome else { return XCTFail("expected sent, got \(outcome)") }
    }

    func testAnEmptyOrUnopenableReplyCountsAsSent() async throws {
        for behaviour in [ReleaseDevice.Behaviour.replyEmpty, .replyUnderOtherKey] {
            let rig = try makeRig(behaviour: behaviour)
            let outcome = try await rig.activator.release()
            guard case .sent = outcome else { return XCTFail("expected sent for \(behaviour), got \(outcome)") }
        }
    }

    func testACloudFailureStopsBeforeAnyConnect() async throws {
        let rig = try makeRig()
        rig.cloud.failResetKey = true
        do {
            _ = try await rig.activator.release()
            XCTFail("expected a throw")
        } catch let error as TuyaBLEActivationError {
            guard case .failed(let step, let reason) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(step, "resetKey")
            XCTAssertTrue(reason.contains("DEVICE_ALREADY_BIND"), reason)
        }
        XCTAssertEqual(rig.transport.connects, 0)
        XCTAssertTrue(rig.device.messages.isEmpty)
    }

    func testADeviceThatIsNotHeardFailsAtFindAndWritesNothing() async throws {
        let rig = try makeRig(withAdvert: false)
        do {
            _ = try await rig.activator.release()
            XCTFail("expected a throw")
        } catch let error as TuyaBLEActivationError {
            guard case .failed(let step, _) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(step, "find")
        }
        XCTAssertEqual(rig.transport.connects, 0)
    }

    func testWithoutProductBytesTheCloudIsNotAsked() async throws {
        let rig = try makeRig(productBytes: nil)
        do {
            _ = try await rig.activator.release()
            XCTFail("expected a throw")
        } catch is TuyaBLEActivationError {}
        XCTAssertTrue(rig.cloud.resetKeyRequests.isEmpty)
        XCTAssertEqual(rig.transport.connects, 0)
    }

    func testABindStatusFailureOrAnUnconfiguredCallDoesNotStopTheRelease() async throws {
        let failing = try makeRig()
        failing.cloud.failBindStatus = true
        let first = try await failing.activator.release()
        XCTAssertEqual(first, .confirmed)
        XCTAssertTrue(failing.log.text.contains("bindStatus: failed"))

        let unconfigured = try makeRig()
        unconfigured.cloud.bindStatusAnswer = nil
        _ = try await unconfigured.activator.release()
        XCTAssertTrue(unconfigured.log.text.contains("bindStatus: not configured"))
    }

    func testWithoutSecurityV2EnabledTheReleaseStopsBeforeAnyCloudCallOrConnect() async throws {
        let rig = try makeRig(enabled: false)
        do {
            _ = try await rig.activator.release()
            XCTFail("expected a throw")
        } catch let error as TuyaBLEActivationError {
            guard case .failed(_, let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("Security V2"), reason)
        }
        XCTAssertEqual(rig.recorder.all, [])
        XCTAssertEqual(rig.transport.connects, 0)
    }

    func testARefusalWithAnotherAckNumberIsStillTheAnswer() async throws {
        let rig = try makeRig(behaviour: .replyRefusedWithoutAck(5))
        let outcome = try await rig.activator.release()
        XCTAssertEqual(outcome, .refused(5), "the SDK takes any code-20 message as the answer")
    }

    // MARK: Redaction

    func testNoKeyReachesTheLog() async throws {
        let rig = try makeRig()
        _ = try await rig.activator.release()
        let text = rig.log.text
        for secret in [F.resetKey, F.resetRandom] {
            let hex = TuyaBLEActivationFrames.hex(secret)
            XCTAssertFalse(text.contains(hex), "lower-case hex in the log")
            XCTAssertFalse(text.contains(hex.uppercased()), "upper-case hex in the log")
            // The activator registered the secret itself: the same text elsewhere comes back redacted.
            XCTAssertEqual(rig.log.scrub("x\(hex)y"), "x\(TuyaBLEActivationLog.redaction)y")
            XCTAssertEqual(rig.log.scrub("x\(hex.uppercased())y"), "x\(TuyaBLEActivationLog.redaction)y")
        }
        XCTAssertTrue(text.contains("== stage 0: release"))
        XCTAssertTrue(text.contains("resetKey: key 16 bytes, iv 16 bytes"))
        XCTAssertTrue(text.contains("ble RELEASE code 20 flag 16"))
    }

}
