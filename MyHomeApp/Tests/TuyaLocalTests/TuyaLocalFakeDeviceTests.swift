import XCTest
@testable import TuyaLocal

/// Live exchange against tools/fake-v35-device.py over loopback TCP. Skipped
/// unless TUYALOCAL_FAKE_DEVICE=1; start the fake first (it needs a
/// `ttcorefunc` module that re-exports tinytuya, see the tool's header):
///
///     TUYALOCAL_FAKE_DEVICE=1 swift test --filter TuyaLocalFakeDeviceTests
///
/// TUYALOCAL_FAKE_HOST / TUYALOCAL_FAKE_PORT override 127.0.0.1 / 6668. No real
/// device is touched.
final class TuyaLocalFakeDeviceTests: XCTestCase {
    /// The fake's hard-coded local key (real_key in fake-v35-device.py).
    private let fakeKey = "thisisarealkey00"

    private func fakeDevice() throws -> TuyaLocalDevice {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["TUYALOCAL_FAKE_DEVICE"] == "1", "set TUYALOCAL_FAKE_DEVICE=1 with the fake running")
        let port = Int(env["TUYALOCAL_FAKE_PORT"] ?? "") ?? 6668
        return TuyaLocalDevice(id: "eb0123456789abcdefghij", ip: env["TUYALOCAL_FAKE_HOST"] ?? "127.0.0.1",
                               localKey: fakeKey, version: .v35, config: Vectors.config(port: port))
    }

    func testStatusReadsTheFakesDataPoints() async throws {
        let dps = try await fakeDevice().status()
        XCTAssertEqual(dps["20"], .bool(true))
        XCTAssertEqual(dps["21"], .string("white"))
        XCTAssertEqual(dps["22"], .int(946))
        XCTAssertEqual(dps["34"], .bool(false))
        XCTAssertEqual(dps.count, 8)
    }

    /// The fake only answers START, FINISH and DP_QUERY_NEW; any other command
    /// gets the text "json obj data unvalid" (cmd 16), which tinytuya's
    /// _decode_payload turns into error 900. So set() proves the CONTROL_NEW
    /// frame is framed, encrypted and answered under the negotiated session
    /// key, and that the reply decodes as tinytuya would.
    func testSetGetsTheFakesUnknownCommandReplyAs900() async throws {
        let device = try fakeDevice()
        do {
            _ = try await device.set(dps: ["1": true])
            XCTFail("the fake never echoes a CONTROL_NEW")
        } catch let error as TuyaLocalError {
            XCTAssertEqual(error.code, TuyaLocalErrorCode.invalidJSON)
            XCTAssertEqual(error.payload, "json obj data unvalid")
        }
    }
}
