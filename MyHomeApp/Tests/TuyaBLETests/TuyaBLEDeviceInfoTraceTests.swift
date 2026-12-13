import XCTest
@testable import TuyaBLE

/// The DEVICE_INFO trace line must show capability and late flags, never the fwKey bytes.
final class TuyaBLEDeviceInfoTraceTests: XCTestCase {
    func testTailShowsCapabilityAndLateFieldsButNotFirmwareKey() {
        var payload = [UInt8](repeating: 0, count: 95)
        payload[85] = 0x08; payload[86] = 0x01; payload[87] = 0x20
        payload += [3, 0xAA, 0xBB, 0xCC]      // fwKey (withheld)
        payload += [0]                        // zigbeeMac
        payload += [1, 0x07]                  // OTA list
        payload += [2, 0x00, 0xF4]            // packetMaxSize
        let line = TuyaBLEDeviceInfo.traceTail(payload)
        XCTAssertTrue(line.contains("capability 080120"), line)
        XCTAssertTrue(line.contains("len 3;"), line)
        XCTAssertFalse(line.lowercased().contains("aabbcc"), line)
        XCTAssertTrue(line.contains("len 2 00f4"), line)
    }

    func testShortPayloadReportsOnlyLength() {
        XCTAssertEqual(TuyaBLEDeviceInfo.traceTail([UInt8](repeating: 0, count: 50)), "tail: length 50")
    }
}
