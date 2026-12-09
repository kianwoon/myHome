import BriturnBLE
import XCTest

/// The shared advert-name -> id rule (desktop store and iOS app).
final class BLENameMatchTests: XCTestCase {
    private let ids = ["briturn-aabbccdd0577", "briturn-aabbccdd04f1", "briturn-aabbccdd1577"]

    func testSuffixMatchesAfterEachPrefix() {
        for name in ["IOTWF4F1", "LEDnetWF4F1", "IOTBT4F1"] {
            let hit = BLENameMatch.match(advertName: name, lightID: "ble-x", candidates: ids, claimed: [:])
            XCTAssertEqual(hit?.id, "briturn-aabbccdd04f1", name)
            XCTAssertEqual(hit?.hitCount, 1, name)
        }
    }

    func testNoMatchForUnknownPrefixOrSuffix() {
        XCTAssertNil(BLENameMatch.match(advertName: "TY577", lightID: "ble-x", candidates: ids, claimed: [:]))
        XCTAssertNil(BLENameMatch.match(advertName: "IOTWF", lightID: "ble-x", candidates: ids, claimed: [:]))
        XCTAssertNil(BLENameMatch.match(advertName: "IOTWFFFF", lightID: "ble-x", candidates: ids, claimed: [:]))
    }

    func testAmbiguousSuffixPrefersAnUnclaimedCandidate() {
        let first = BLENameMatch.match(advertName: "IOTWF577", lightID: "ble-a", candidates: ids, claimed: [:])
        XCTAssertEqual(first?.id, "briturn-aabbccdd0577")
        XCTAssertEqual(first?.hitCount, 2)
        let second = BLENameMatch.match(advertName: "IOTWF577", lightID: "ble-b", candidates: ids,
                                        claimed: ["briturn-aabbccdd0577": ["ble-a"]])
        XCTAssertEqual(second?.id, "briturn-aabbccdd1577")
        // The light's own claim does not count against it.
        let again = BLENameMatch.match(advertName: "IOTWF577", lightID: "ble-a", candidates: ids,
                                       claimed: ["briturn-aabbccdd0577": ["ble-a"]])
        XCTAssertEqual(again?.id, "briturn-aabbccdd0577")
    }
}
