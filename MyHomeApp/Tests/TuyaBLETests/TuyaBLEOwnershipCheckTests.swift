import XCTest
@testable import TuyaBLE

final class TuyaBLEOwnershipCheckTests: XCTestCase {
    private let product: [UInt8] = [0x0A, 0xBC, 0x01, 0xFF]

    func testOwnedDeviceReportsBindingAndGrantAndSendsUpperHexProduct() async {
        let cloud = FakeActivationCloud(recorder: OrderRecorder())
        cloud.bindStatusAnswer = true
        let check = await TuyaBLEOwnershipCheck.run(cloud: cloud, uuid: ActivationFixture.uuid, productIDRaw: product)
        XCTAssertEqual(check, TuyaBLEOwnershipCheck(bindStatus: .bound, resetKey: .granted))
        XCTAssertEqual(cloud.resetKeyRequests.first?.encryptedValue, "0ABC01FF")
        XCTAssertEqual(cloud.resetKeyRequests.first?.mac, "")
        XCTAssertEqual(cloud.bindStatusRequests.first?.encryptValue, "0ABC01FF")
        XCTAssertEqual(cloud.bindStatusRequests.first?.uuid, ActivationFixture.uuid)
    }

    func testRefusalsAreReportedPerCallAndCarryNoSecret() async {
        let cloud = FakeActivationCloud(recorder: OrderRecorder())
        cloud.failBindStatus = true
        cloud.failResetKey = true
        let check = await TuyaBLEOwnershipCheck.run(cloud: cloud, uuid: ActivationFixture.uuid, productIDRaw: product)
        guard case .refused = check.bindStatus, case .refused(let reason) = check.resetKey else {
            return XCTFail("expected both refused, got \(check)")
        }
        XCTAssertTrue(reason.contains("DEVICE_ALREADY_BIND"))
        // Both calls still ran: one refusal does not skip the other.
        XCTAssertEqual(cloud.bindStatusRequests.count, 1)
        XCTAssertEqual(cloud.resetKeyRequests.count, 1)
    }

    func testReportCarriesTheAnswerOfACheckedDeviceOnly() async throws {
        let cloud = FakeActivationCloud(recorder: OrderRecorder())
        cloud.failResetKey = true
        let check = await TuyaBLEOwnershipCheck.run(cloud: cloud, uuid: ActivationFixture.uuid, productIDRaw: product)
        let empty = TuyaBLENearbyReport.diagnosticsText(devices: [], ownership: ["x": check])
        XCTAssertFalse(empty.contains("ownership"))
        XCTAssertTrue(String(describing: check.resetKey).contains("DEVICE_ALREADY_BIND"))
    }

    func testUnconfiguredBindStatusAndGrantedKeyNeverExposeTheKey() async {
        let cloud = FakeActivationCloud(recorder: OrderRecorder())
        cloud.bindStatusAnswer = nil
        let check = await TuyaBLEOwnershipCheck.run(cloud: cloud, uuid: ActivationFixture.uuid, productIDRaw: product)
        XCTAssertEqual(check.bindStatus, .notConfigured)
        XCTAssertEqual(check.resetKey, .granted)
        let shown = String(describing: check)
        XCTAssertFalse(shown.contains(TuyaBLEActivationFrames.hex(ActivationFixture.resetKey)))
        XCTAssertFalse(shown.contains(TuyaBLEActivationFrames.hex(ActivationFixture.resetRandom)))
    }
}
