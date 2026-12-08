import Foundation
import XCTest
@testable import TuyaCloud

/// Option matching and display-scale conversion used by the voice agent.
final class TuyaControlInputTests: XCTestCase {
    private let options = ["auto_mode", "cool", "Low-Speed"]

    func testEnumMatchesRawAndReadableLabel() {
        XCTAssertEqual(TuyaControlInput.enumOption("auto_mode", in: options), "auto_mode")
        XCTAssertEqual(TuyaControlInput.enumOption("Auto mode", in: options), "auto_mode")
        XCTAssertEqual(TuyaControlInput.enumOption("  COOL ", in: options), "cool")
        XCTAssertEqual(TuyaControlInput.enumOption("low speed", in: options), "Low-Speed")
    }

    func testEnumRejectsUnknownAndBlank() {
        XCTAssertNil(TuyaControlInput.enumOption("heat", in: options))
        XCTAssertNil(TuyaControlInput.enumOption("   ", in: options))
        XCTAssertNil(TuyaControlInput.enumOption("cool", in: []))
    }

    func testNumberSnapsToStepOnDisplayedScale() {
        let range = TuyaValueRange(min: 100, max: 300, scale: 1, step: 5, unit: "C")
        XCTAssertEqual(range.raw(fromDisplay: 21.3), 215)
        XCTAssertEqual(range.raw(fromDisplay: 10), 100)
        XCTAssertEqual(range.raw(fromDisplay: 30), 300)
    }

    func testNumberWithinHalfStepOfAnEndClamps() {
        let range = TuyaValueRange(min: 0, max: 100, scale: 0, step: 10, unit: nil)
        XCTAssertEqual(range.raw(fromDisplay: 103), 100)
        XCTAssertEqual(range.raw(fromDisplay: -4), 0)
    }

    func testNumberOutOfRangeOrNotFiniteIsRefused() {
        let range = TuyaValueRange(min: 0, max: 100, scale: 0, step: 10, unit: nil)
        XCTAssertNil(range.raw(fromDisplay: 150))
        XCTAssertNil(range.raw(fromDisplay: -50))
        XCTAssertNil(range.raw(fromDisplay: .nan))
        XCTAssertNil(range.raw(fromDisplay: .infinity))
    }
}
