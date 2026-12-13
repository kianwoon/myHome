import XCTest
@testable import BriturnCloud

final class BriturnResetTests: XCTestCase {
    func testResetBodyIsExactlyDeviceIdAndHomeIdAsNumbers() {
        let body = BriturnResetBody.reset(deviceID: 11, homeID: 7)
        XCTAssertEqual(Set(body.keys), ["deviceId", "homeId"])
        XCTAssertEqual(body["deviceId"] as? Int, 11)
        XCTAssertEqual(body["homeId"] as? Int, 7)
        XCTAssertEqual(BriturnResetEndpoint.reset, "/app/device/reset")
    }
}
