import XCTest
@testable import HomeReach

final class LitBrightnessTests: XCTestCase {
    private func light(_ id: String, _ on: Bool?, _ percent: Int?) -> LitLight {
        LitLight(id: id, isOn: on, percent: percent)
    }

    func testOnlyLightsKnownToBeOnAreTouchedAndAveraged() {
        let lit = LitBrightness([light("a", true, 80), light("off", false, 10), light("b", true, 41), light("unknown", nil, 100)])
        XCTAssertEqual(lit?.ids, ["a", "b"])
        XCTAssertEqual(lit?.average, 61)
    }

    func testNothingLitMeansNoBar() {
        XCTAssertNil(LitBrightness([]))
        XCTAssertNil(LitBrightness([light("a", false, 80), light("b", nil, 80)]))
    }

    func testALitLightWithoutALevelIsSetButNotAveraged() {
        let lit = LitBrightness([light("a", true, nil), light("b", true, 30)])
        XCTAssertEqual(lit?.ids, ["a", "b"])
        XCTAssertEqual(lit?.average, 30)
        XCTAssertEqual(LitBrightness([light("a", true, nil)])?.average, 1)
    }

    func testARememberedLevelCountsOnlyWhenNothingIsCurrent() {
        let old = LitLight(id: "old", isOn: true, percent: 22, percentIsOld: true)
        let mixed = LitBrightness([light("a", true, 80), light("b", true, 80), old])
        XCTAssertEqual(mixed?.average, 80)
        XCTAssertEqual(mixed?.ids, ["a", "b", "old"])
        XCTAssertEqual(LitBrightness([old, light("c", true, nil)])?.average, 22)
    }

    func testRawKeepsTheDeclaredRangeAndStep() {
        XCTAssertEqual(LitBrightness.raw(percent: 37, in: 1...100, step: 1), 37)
        XCTAssertEqual(LitBrightness.raw(percent: 37, in: 1...100, step: 10), 40)
        XCTAssertEqual(LitBrightness.raw(percent: 1, in: 1...100, step: 10), 1)
        XCTAssertEqual(LitBrightness.raw(percent: 100, in: 1...100, step: 10), 100)
        XCTAssertEqual(LitBrightness.raw(percent: 0, in: 10...1000, step: nil), 10)
        XCTAssertEqual(LitBrightness.raw(percent: 50, in: 10...1000, step: 0), 500)
    }

    func testPercentOfARawValue() {
        XCTAssertEqual(LitBrightness.percent(raw: 500, in: 10...1000), 50)
        XCTAssertEqual(LitBrightness.percent(raw: 0, in: 1...100), 1)
        XCTAssertEqual(LitBrightness.percent(raw: 250, in: 1...100), 100)
        XCTAssertNil(LitBrightness.percent(raw: 5, in: 0...0))
    }
}
