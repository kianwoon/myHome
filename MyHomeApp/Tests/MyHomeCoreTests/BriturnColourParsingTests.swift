import XCTest
@testable import BriturnCloud

/// Text colour input for the voice agent: hex or "r,g,b".
final class BriturnColourParsingTests: XCTestCase {
    private func parsed(_ text: String) -> [Int]? {
        BriturnColour.parse(text).map { [$0.red, $0.green, $0.blue] }
    }

    func testHexForms() {
        XCTAssertEqual(parsed("#FF8000"), [255, 128, 0])
        XCTAssertEqual(parsed("ff8000"), [255, 128, 0])
        XCTAssertEqual(parsed("0xFF8000"), [255, 128, 0])
        XCTAssertEqual(parsed("#f80"), [255, 136, 0])
        XCTAssertEqual(parsed("  #00ff00 "), [0, 255, 0])
    }

    func testChannelForms() {
        XCTAssertEqual(parsed("255,128,0"), [255, 128, 0])
        XCTAssertEqual(parsed("255, 128, 0"), [255, 128, 0])
        XCTAssertEqual(parsed("255 128 0"), [255, 128, 0])
        XCTAssertEqual(parsed("0;0;255"), [0, 0, 255])
    }

    func testRejectsMalformedInput() {
        XCTAssertNil(parsed(""))
        XCTAssertNil(parsed("red"))
        XCTAssertNil(parsed("#12345"))
        XCTAssertNil(parsed("#GG0000"))
        XCTAssertNil(parsed("256,0,0"))
        XCTAssertNil(parsed("-1,0,0"))
        XCTAssertNil(parsed("1,2"))
        XCTAssertNil(parsed("1,2,3,4"))
    }

    func testHexRoundTrip() {
        XCTAssertEqual(BriturnColour.hex((255, 128, 0)), "#FF8000")
        XCTAssertEqual(BriturnColour.hex((0, 0, 0)), "#000000")
        XCTAssertEqual(BriturnColour.hex((300, -4, 5)), "#FF0005")
        let rgb = BriturnColour.parse("#1A2B3C")
        XCTAssertEqual(rgb.map(BriturnColour.hex), "#1A2B3C")
    }
}
