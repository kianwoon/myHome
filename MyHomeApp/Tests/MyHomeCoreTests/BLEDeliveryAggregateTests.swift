import XCTest
@testable import BriturnBLE

final class BLEDeliveryAggregateTests: XCTestCase {
    private func make(expected: Int, _ results: Box) -> BLEDeliveryAggregate {
        BLEDeliveryAggregate(expected: expected) { results.values.append($0) }
    }

    private final class Box { var values: [Bool] = [] }

    func testAllAckedReportsTrueOnce() {
        let box = Box()
        let aggregate = make(expected: 3, box)
        aggregate.report(true)
        aggregate.report(true)
        XCTAssertEqual(box.values, [], "no result before the last ack")
        aggregate.report(true)
        XCTAssertEqual(box.values, [true])
        aggregate.report(true)
        XCTAssertEqual(box.values, [true], "extra reports are ignored")
    }

    func testOneFailureReportsFalseOnce() {
        let box = Box()
        let aggregate = make(expected: 3, box)
        aggregate.report(true)
        aggregate.report(false)
        XCTAssertEqual(box.values, [false])
        aggregate.report(false)
        aggregate.report(true)
        XCTAssertEqual(box.values, [false], "later reports are ignored")
    }

    func testFirstWriteFailingReportsAtOnce() {
        let box = Box()
        let aggregate = make(expected: 2, box)
        aggregate.report(false)
        XCTAssertEqual(box.values, [false])
    }

    func testSingleWrite() {
        let box = Box()
        make(expected: 1, box).report(true)
        XCTAssertEqual(box.values, [true])
    }

    @MainActor
    func testSendBriturnWithoutLivePeripheralReportsNothing() {
        let manager = BLEManager(startCentral: false)
        var called = false
        let sent = manager.sendBriturn(id: "ble-none", on: true, color: nil, brightness: nil, white: false,
                                       cct: nil, cctBrightness: 100, delivered: { _ in called = true })
        XCTAssertFalse(sent)
        XCTAssertFalse(called)
    }
}
