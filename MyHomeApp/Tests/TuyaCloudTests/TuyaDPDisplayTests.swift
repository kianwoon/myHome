import Foundation
import XCTest
@testable import TuyaCloud

/// Labels, enum options and value scaling come only from the schema entry.
final class TuyaDPDisplayTests: XCTestCase {
    private func spec(_ json: String) throws -> TuyaProductSpec {
        TuyaProductSpec.normalise(try TuyaJSON.parse(Data(json.utf8)).items)
    }

    func testNameIsParsedAndTrimmed() throws {
        let product = try spec("""
        [{"id": 1, "code": "a_b", "name": "  Main switch ", "property": {"type": "bool"}},
         {"id": 2, "code": "c", "name": "   ", "property": {"type": "bool"}},
         {"id": 3, "code": "d", "property": {"type": "bool"}}]
        """)
        XCTAssertEqual(product.spec["1"]?.name, "Main switch")
        XCTAssertNil(product.spec["2"]?.name)
        XCTAssertNil(product.spec["3"]?.name)
    }

    func testLabelUsesNameElseReadableCode() throws {
        let product = try spec("""
        [{"id": 1, "code": "fan_speed_pct", "name": "Speed", "property": {"type": "bool"}},
         {"id": 2, "code": "fan_speed_pct", "property": {"type": "bool"}},
         {"id": 3, "code": "__odd__code", "property": {"type": "bool"}}]
        """)
        let english = Locale.Language(identifier: "en")
        XCTAssertEqual(product.spec["1"]?.label(readerLanguage: english), "Speed")
        XCTAssertEqual(product.spec["2"]?.label(readerLanguage: english), "Fan speed pct")
        XCTAssertEqual(product.spec["3"]?.label(readerLanguage: english), "Odd code")
        XCTAssertEqual(TuyaDPSpec.readable("low_power"), "Low power")
        XCTAssertEqual(TuyaDPSpec.readable("___"), "___")
    }

    func testNameInAnotherScriptFallsBackToReadableCode() throws {
        let product = try spec("""
        [{"id": 1, "code": "percent_control", "name": "开启百分比控制", "property": {"type": "bool"}}]
        """)
        let dp = try XCTUnwrap(product.spec["1"])
        XCTAssertEqual(dp.label(readerLanguage: Locale.Language(identifier: "en")), "Percent control")
        XCTAssertEqual(dp.label(readerLanguage: Locale.Language(identifier: "zh-Hans")), "开启百分比控制")
    }

    func testEnumOptionsKeepRawStrings() throws {
        let product = try spec("""
        [{"id": 4, "code": "mode", "property": {"type": "enum", "range": ["auto_mode", "cool"]}},
         {"id": 5, "code": "b", "property": {"type": "bool"}}]
        """)
        XCTAssertEqual(product.spec["4"]?.enumOptions, ["auto_mode", "cool"])
        XCTAssertEqual(product.spec["5"]?.enumOptions, [])
    }

    func testValueRangeScalesDisplayByTenToTheScale() throws {
        let product = try spec("""
        [{"id": 6, "code": "temp", "property": {"type": "value", "min": 100, "max": 300, "scale": 1, "step": 5, "unit": "C"}}]
        """)
        let range = try XCTUnwrap(product.spec["6"]?.valueRange)
        XCTAssertEqual(range.displayMin, 10.0, accuracy: 1e-9)
        XCTAssertEqual(range.displayMax, 30.0, accuracy: 1e-9)
        XCTAssertEqual(range.displayStep, 0.5, accuracy: 1e-9)
        XCTAssertEqual(range.display(215), 21.5, accuracy: 1e-9)
        XCTAssertEqual(range.formatted(raw: 215), "21.5 C")
    }

    func testSnappingClampsAndRoundsToStep() {
        let range = TuyaValueRange(min: 10, max: 100, scale: 0, step: 10, unit: nil)
        XCTAssertEqual(range.snappedRaw(fromDisplay: 34), 30)
        XCTAssertEqual(range.snappedRaw(fromDisplay: 36), 40)
        XCTAssertEqual(range.snappedRaw(fromDisplay: -5), 10)
        XCTAssertEqual(range.snappedRaw(fromDisplay: 500), 100)
        // max not on the step grid: never exceeds it.
        let odd = TuyaValueRange(min: 0, max: 25, scale: 0, step: 10, unit: nil)
        XCTAssertEqual(odd.snappedRaw(fromDisplay: 25), 20)
        // scaled: 21.3 on a 0.5 grid (raw step 5, scale 1) -> raw 215.
        let scaled = TuyaValueRange(min: 100, max: 300, scale: 1, step: 5, unit: nil)
        XCTAssertEqual(scaled.snappedRaw(fromDisplay: 21.3), 215)
        XCTAssertEqual(scaled.formatted(raw: 100), "10.0")
    }

    func testRangeDefaultsAndRejection() throws {
        let product = try spec("""
        [{"id": 1, "code": "a", "property": {"type": "value", "min": 0, "max": 10}},
         {"id": 2, "code": "b", "property": {"type": "value", "min": 5}},
         {"id": 3, "code": "c", "property": {"type": "value", "min": 9, "max": 9}}]
        """)
        let range = try XCTUnwrap(product.spec["1"]?.valueRange)
        XCTAssertEqual(range.scale, 0)
        XCTAssertEqual(range.step, 1)
        XCTAssertNil(range.unit)
        XCTAssertNil(product.spec["2"]?.valueRange)
        XCTAssertNil(product.spec["3"]?.valueRange)
    }

    func testSameValueTreatsIntAndDoubleAlike() {
        XCTAssertTrue(TuyaJSON.int(5).sameValue(as: .double(5.0)))
        XCTAssertFalse(TuyaJSON.int(5).sameValue(as: .int(6)))
        XCTAssertTrue(TuyaJSON.string("a").sameValue(as: .string("a")))
        XCTAssertFalse(TuyaJSON.bool(true).sameValue(as: .int(1)))
    }
}
