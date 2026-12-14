import XCTest
@testable import BriturnCloud

final class BriturnDisplayColourTests: XCTestCase {
    private let warm = BriturnRGB(red: 1, green: 0.722, blue: 0.4)
    private let cool = BriturnRGB(red: 0.902, green: 0.941, blue: 1)

    private func state(on: Bool = true, r: Int = 0, g: Int = 0, b: Int = 0, w: Int = 0, cool: Int = 0) -> BriturnState {
        BriturnState(on: on, rawPower: on ? 1 : 0, mode: 0, r: r, g: g, b: b, w: w, cool: cool)
    }

    func testDimRedNormalisesToFullRed() {
        let colour = state(r: 25).displayColour(warm: warm, cool: cool)
        XCTAssertEqual(colour, BriturnRGB(red: 1, green: 0, blue: 0))
    }

    func testColourChannelsKeepTheirRatio() {
        let colour = state(r: 100, g: 50).displayColour(warm: warm, cool: cool)
        XCTAssertEqual(colour, BriturnRGB(red: 1, green: 0.5, blue: 0))
    }

    func testWhiteBlendEndpoints() {
        XCTAssertEqual(state(w: 200).displayColour(warm: warm, cool: cool), warm)
        XCTAssertEqual(state(cool: 200).displayColour(warm: warm, cool: cool), cool)
        let middle = state(w: 100, cool: 100).displayColour(warm: warm, cool: cool)
        XCTAssertEqual(middle, warm.mixed(with: cool, fraction: 0.5))
    }

    func testNilWhenOffOrUnlit() {
        XCTAssertNil(state(on: false, r: 255).displayColour(warm: warm, cool: cool))
        XCTAssertNil(state(on: false, w: 200).displayColour(warm: warm, cool: cool))
        XCTAssertNil(state().displayColour(warm: warm, cool: cool))
    }

    func testAverageOfColours() {
        let red = BriturnRGB(red: 1, green: 0, blue: 0)
        let blue = BriturnRGB(red: 0, green: 0, blue: 1)
        XCTAssertEqual(BriturnRGB.average([red, blue]), BriturnRGB(red: 0.5, green: 0, blue: 0.5))
        XCTAssertEqual(BriturnRGB.average([red]), red)
        XCTAssertNil(BriturnRGB.average([]))
    }

    func testWhiteFromCCTMapsRangeEndsToEndpoints() {
        let range = BriturnControlRange.cct
        XCTAssertEqual(BriturnRGB.white(cct: range.lowerBound, warm: warm, cool: cool), warm)
        XCTAssertEqual(BriturnRGB.white(cct: range.upperBound, warm: warm, cool: cool), cool)
        XCTAssertEqual(BriturnRGB.white(cct: range.upperBound * 5, warm: warm, cool: cool), cool)
        XCTAssertEqual(BriturnRGB.white(cct: -1, warm: warm, cool: cool), warm)
    }

    func testForegroundIsWhiteOnBlueAndBlackOnWarmWhite() {
        XCTAssertTrue(BriturnRGB(red: 0, green: 0, blue: 1).prefersWhiteForeground)
        XCTAssertFalse(warm.prefersWhiteForeground)
        XCTAssertFalse(BriturnRGB(red: 1, green: 1, blue: 0).prefersWhiteForeground)
        XCTAssertTrue(BriturnRGB(red: 0, green: 0, blue: 0).prefersWhiteForeground)
    }

    func testComponentsAreHeldToUnitRange() {
        let colour = BriturnRGB(red: 2, green: -1, blue: 0.5)
        XCTAssertEqual(colour, BriturnRGB(red: 1, green: 0, blue: 0.5))
    }
}
