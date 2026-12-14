import XCTest
@testable import KeepOn

final class KeepOnSelectionTests: XCTestCase {
    private struct Item: Equatable { let key: String }
    private func items(_ keys: String...) -> [Item] { keys.map(Item.init) }
    private func select(_ list: [Item], _ keepOn: Set<String>) -> KeepOnSelection<Item> {
        KeepOn.select(list, key: { $0.key }, keepOn: keepOn)
    }

    func testNothingMarkedSwitchesEverything() {
        let result = select(items("a", "b", "c"), [])
        XCTAssertEqual(result.toSwitch, items("a", "b", "c"))
        XCTAssertEqual(result.kept, [])
    }

    func testMarkedItemsAreKeptAndOrderIsPreserved() {
        let result = select(items("a", "b", "c", "d"), ["b", "d"])
        XCTAssertEqual(result.toSwitch, items("a", "c"))
        XCTAssertEqual(result.kept, items("b", "d"))
    }

    func testEverythingMarkedSwitchesNothing() {
        let result = select(items("a", "b"), ["a", "b"])
        XCTAssertEqual(result.toSwitch, [])
        XCTAssertEqual(result.kept, items("a", "b"))
    }

    func testStaleKeysForMissingItemsAreIgnored() {
        let result = select(items("a"), ["gone", "also-gone"])
        XCTAssertEqual(result.toSwitch, items("a"))
        XCTAssertEqual(result.kept, [])
    }

    func testEmptyInput() {
        let result = select([], ["a"])
        XCTAssertEqual(result.toSwitch, [])
        XCTAssertEqual(result.kept, [])
    }

    func testKeysAreKindPrefixedSoSameIdOfAnotherKindIsNotKept() {
        let result = select(items("tuya:1", "briturn:1"), ["tuya:1"])
        XCTAssertEqual(result.toSwitch, items("briturn:1"))
        XCTAssertEqual(result.kept, items("tuya:1"))
    }
}
