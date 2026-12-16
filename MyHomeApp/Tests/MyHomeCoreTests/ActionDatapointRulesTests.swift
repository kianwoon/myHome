import XCTest
@testable import MyHomeCore

/// The "actionCodes" of the "home" dictionary: action dp code -> status dp code.
final class ActionDatapointRulesTests: XCTestCase {
    private func plist(_ home: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["home": home], format: .xml, options: 0)
    }

    func testPresentParsesActionAndStatus() throws {
        let rules = ActionDatapointRules(plist: try plist(["actionCodes": ["act": "state"]]))
        XCTAssertTrue(rules.isAction(code: "act"))
        XCTAssertEqual(rules.statusCode(forAction: "act"), "state")
        XCTAssertFalse(rules.isAction(code: "state"))
    }

    func testAbsentIsEmpty() throws {
        let rules = ActionDatapointRules(plist: try plist(["closedAtPercent": 0]))
        XCTAssertEqual(rules, ActionDatapointRules())
        XCTAssertFalse(rules.isAction(code: "act"))
        XCTAssertEqual(ActionDatapointRules(plist: Data()), ActionDatapointRules())
    }

    func testEmptyStatusIsActionWithoutStatus() throws {
        let rules = ActionDatapointRules(plist: try plist(["actionCodes": ["act": "", "": "x"]]))
        XCTAssertTrue(rules.isAction(code: "act"))
        XCTAssertNil(rules.statusCode(forAction: "act"))
        XCTAssertFalse(rules.isAction(code: ""))
    }

    func testIndependentOfPositionRules() throws {
        let home: [String: Any] = ["actionCodes": ["act": "state"]]
        XCTAssertNil(DeviceReadingRules(dictionary: home))
        XCTAssertTrue(ActionDatapointRules(dictionary: home).isAction(code: "act"))
    }
}
