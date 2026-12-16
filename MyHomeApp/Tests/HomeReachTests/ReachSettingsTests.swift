import XCTest
@testable import HomeReach

final class ReachSettingsTests: XCTestCase {
    private let full = """
    {"nearbyHoldSeconds": 300, "bluetoothValueFreshSeconds": 600, "quietAfterDays": 30, "tapBudgetSeconds": 10, "lanFreshSeconds": 120}
    """

    private func decode(_ json: String) throws -> ReachSettings {
        try JSONDecoder().decode(ReachSettings.self, from: Data(json.utf8))
    }

    func testDecodesAFullConfiguration() throws {
        let settings = try decode(full)
        XCTAssertEqual(settings, fixtureSettings())
        let again = try JSONDecoder().decode(ReachSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(again, settings)
    }

    func testEveryKeyIsRequired() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(full.utf8)) as? [String: Any])
        for key in object.keys {
            var partial = object
            partial[key] = nil
            let data = try JSONSerialization.data(withJSONObject: partial)
            XCTAssertThrowsError(try JSONDecoder().decode(ReachSettings.self, from: data), "missing \(key)") { error in
                guard case DecodingError.keyNotFound(let missing, _) = error else { return XCTFail("\(error)") }
                XCTAssertEqual(missing.stringValue, key)
            }
        }
    }

    func testNonPositiveOrNonFiniteValuesAreRejected() throws {
        XCTAssertThrowsError(try decode(full.replacingOccurrences(of: "\"nearbyHoldSeconds\": 300", with: "\"nearbyHoldSeconds\": 0")))
        XCTAssertThrowsError(try decode(full.replacingOccurrences(of: "\"quietAfterDays\": 30", with: "\"quietAfterDays\": -1")))
        XCTAssertThrowsError(try ReachSettings(nearbyHoldSeconds: .nan, bluetoothValueFreshSeconds: 1, quietAfterDays: 1,
                                               tapBudgetSeconds: 1, lanFreshSeconds: 1)) { error in
            XCTAssertEqual(error as? ReachSettings.Invalid, ReachSettings.Invalid(key: "nearbyHoldSeconds"))
        }
        XCTAssertThrowsError(try ReachSettings(nearbyHoldSeconds: 1, bluetoothValueFreshSeconds: 1, quietAfterDays: 1,
                                               tapBudgetSeconds: .infinity, lanFreshSeconds: 1))
    }
}
