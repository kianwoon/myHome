import Foundation
import XCTest
@testable import TuyaCloud

final class TuyaCloudListStateTests: XCTestCase {
    private func object(_ text: String) throws -> TuyaJSONObject {
        let json = try TuyaJSON.parse(text)
        return try XCTUnwrap(json.objectValue)
    }

    func testReadsOnlineLastReportAndKeptValues() throws {
        let raw = try object(#"{"devId":"d1","dpMaxTime":1797163439827,"dps":{"1":true,"2":null,"3":4},"moduleMap":{"wifi":{"isOnline":false}}}"#)
        let state = TuyaCloudListState.parse(raw)
        XCTAssertEqual(state.online, false)
        XCTAssertEqual(state.lastReport, Date(timeIntervalSince1970: 1_797_163_439.827))
        XCTAssertEqual(state.dps, ["1": .bool(true), "3": .int(4)])
    }

    func testReadsTheValuesFromDataPointInfoAndFromAJSONString() throws {
        let raw = try object(#"{"devId":"d1","dataPointInfo":{"dpMaxTime":"1771988371338"},"dps":"{\"1\":false}"}"#)
        let state = TuyaCloudListState.parse(raw)
        XCTAssertNil(state.online)
        XCTAssertEqual(state.lastReport, Date(timeIntervalSince1970: 1_771_988_371.338))
        XCTAssertEqual(state.dps, ["1": .bool(false)])
    }

    func testAZeroOrNegativeLastReportIsNoReport() throws {
        XCTAssertNil(TuyaCloudListState.parse(try object(#"{"devId":"d1","dpMaxTime":0}"#)).lastReport)
        XCTAssertNil(TuyaCloudListState.parse(try object(#"{"devId":"d1","dpMaxTime":"-5"}"#)).lastReport)
    }

    func testAnEntryWithNoneOfThemIsEmpty() throws {
        let state = TuyaCloudListState.parse(try object(#"{"devId":"d1"}"#))
        XCTAssertNil(state.online)
        XCTAssertNil(state.lastReport)
        XCTAssertTrue(state.dps.isEmpty)
    }
}
