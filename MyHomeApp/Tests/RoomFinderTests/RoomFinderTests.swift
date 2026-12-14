import XCTest
@testable import RoomFinder

final class RoomFinderTests: XCTestCase {
    private let rule = RoomFinderRule(marginDb: 6, minimumDbm: -85, ceilingDbm: 0)

    private func reading(_ id: String, _ samples: Int...) -> RoomFinderReading {
        RoomFinderReading(lightID: id, samples: samples)
    }

    private func find(_ readings: [RoomFinderReading], _ rooms: [String: String]) -> RoomFinderOutcome {
        RoomFinder.find(readings: readings, roomByLight: rooms, rule: rule)
    }

    func testClearWinnerIsChosen() {
        let outcome = find([reading("a", -50, -52, -51), reading("b", -70, -72, -71)], ["a": "den", "b": "hall"])
        XCTAssertEqual(outcome, .room("den"))
    }

    func testMarginExactlyMetIsChosen() {
        let outcome = find([reading("a", -60), reading("b", -66)], ["a": "den", "b": "hall"])
        XCTAssertEqual(outcome, .room("den"))
    }

    func testCloseRoomsAreOffered() {
        let outcome = find([reading("a", -60), reading("b", -65)], ["a": "den", "b": "hall"])
        XCTAssertEqual(outcome, .choose(["den", "hall"]))
    }

    func testChooseListsStrongestFirst() {
        let outcome = find([reading("a", -65), reading("b", -60)], ["a": "den", "b": "hall"])
        XCTAssertEqual(outcome, .choose(["hall", "den"]))
    }

    func testNothingHeardIsNone() {
        XCTAssertEqual(find([], ["a": "den"]), .none)
        XCTAssertEqual(find([reading("a")], ["a": "den"]), .none)
    }

    func testLightsWithNoRoomAreIgnored() {
        XCTAssertEqual(find([reading("x", -40)], ["a": "den"]), .none)
        XCTAssertEqual(find([reading("x", -40), reading("a", -70)], ["a": "den"]), .room("den"))
    }

    func testTooWeakIsNone() {
        XCTAssertEqual(find([reading("a", -90, -91, -92)], ["a": "den"]), .none)
    }

    func testWeakRunnerUpFarBelowStillLetsTheBestWin() {
        let outcome = find([reading("a", -80), reading("b", -88)], ["a": "den", "b": "hall"])
        XCTAssertEqual(outcome, .room("den"))
    }

    func testWeakRunnerUpWithinMarginStillMakesAChoice() {
        // The best passes the minimum (-84), the runner-up does not (-86) but is within the margin.
        let outcome = find([reading("a", -84), reading("b", -86)], ["a": "den", "b": "hall"])
        XCTAssertEqual(outcome, .choose(["den", "hall"]))
    }

    func testBestExactlyAtMinimumCounts() {
        XCTAssertEqual(find([reading("a", -85)], ["a": "den"]), .room("den"))
    }

    func testOnlyOneRoomHeardIsThatRoom() {
        XCTAssertEqual(find([reading("a", -80)], ["a": "den", "b": "hall"]), .room("den"))
    }

    func testRoomScoreIsItsStrongestLight() {
        // The den has one near light and one far one; the hall has two middling ones. The den's score
        // is its near light (-55), not the mean of its lights, so it beats the hall (-62) by 7.
        let outcome = find([reading("a1", -55), reading("a2", -84), reading("b1", -62), reading("b2", -63)],
                           ["a1": "den", "a2": "den", "b1": "hall", "b2": "hall"])
        XCTAssertEqual(outcome, .room("den"))
    }

    func testMedianIgnoresAStraySpike() {
        // One strong stray advert does not make a far light look near.
        let outcome = find([reading("a", -90, -90, -40, -90, -90), reading("b", -62, -63, -62)],
                           ["a": "den", "b": "hall"])
        XCTAssertEqual(outcome, .room("hall"))
    }

    func testEvenCountMedianAveragesTheMiddle() {
        XCTAssertEqual(RoomFinder.median([-60, -70, -50, -80]), -65)
        XCTAssertEqual(RoomFinder.median([-60, -70, -50]), -60)
        XCTAssertNil(RoomFinder.median([]))
    }

    func testUnavailableSampleIsDropped() {
        // 127 is CoreBluetooth's "no reading"; a light with only that is not heard.
        XCTAssertEqual(find([reading("a", 127, 127)], ["a": "den"]), .none)
        XCTAssertEqual(find([reading("a", 127, -60, -61)], ["a": "den"]), .room("den"))
    }

    func testEqualScoresOrderByRoomIDNotInputOrder() {
        let rooms = ["a": "den", "b": "hall"]
        XCTAssertEqual(find([reading("a", -60), reading("b", -60)], rooms), .choose(["den", "hall"]))
        XCTAssertEqual(find([reading("b", -60), reading("a", -60)], rooms), .choose(["den", "hall"]))
    }
}
