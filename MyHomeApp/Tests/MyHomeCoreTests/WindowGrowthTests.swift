import CoreGraphics
import Foundation
import MyHomeCore
import XCTest

final class WindowGrowthTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 7680, height: 2160)

    func testGrowsRightWhenThereIsRoom() {
        let frame = CGRect(x: 5616, y: 239, width: 1091, height: 950)
        let grown = WindowGrowth.grown(frame, by: 360, within: screen)
        XCTAssertEqual(grown, CGRect(x: 5616, y: 239, width: 1451, height: 950))
    }

    func testMovesLeftAtTheScreenEdge() {
        let frame = CGRect(x: 7680 - 1091, y: 239, width: 1091, height: 950)
        let grown = WindowGrowth.grown(frame, by: 360, within: screen)
        XCTAssertEqual(grown, CGRect(x: 7680 - 1451, y: 239, width: 1451, height: 950))
    }

    func testNeverWiderThanTheScreen() {
        let frame = CGRect(x: 100, y: 0, width: 7500, height: 2160)
        XCTAssertEqual(WindowGrowth.grown(frame, by: 360, within: screen),
                       CGRect(x: 0, y: 0, width: 7680, height: 2160))
    }

    func testNilWhenItCannotGrow() {
        XCTAssertNil(WindowGrowth.grown(screen, by: 360, within: screen))
    }

    func testShrinkUndoesGrow() {
        let frame = CGRect(x: 7680 - 1091, y: 239, width: 1091, height: 950)
        let grown = WindowGrowth.grown(frame, by: 360, within: screen)!
        let back = WindowGrowth.shrunk(grown, grownBy: grown.width - frame.width, shiftedBy: frame.minX - grown.minX)
        XCTAssertEqual(back, frame)
    }

    func testSwitchReadsThePlist() throws {
        let on = try PropertyListSerialization.data(
            fromPropertyList: ["window": ["inspectorGrowsWindow": true]], format: .xml, options: 0)
        XCTAssertTrue(MacTheme.inspectorGrowsWindow(from: on))
        let missing = try PropertyListSerialization.data(fromPropertyList: ["home": [:]], format: .xml, options: 0)
        XCTAssertFalse(MacTheme.inspectorGrowsWindow(from: missing))
    }
}
