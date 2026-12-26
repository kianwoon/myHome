import XCTest
@testable import HomeAgent

final class SpokenNameMatchTests: XCTestCase {
    private let home: [SpokenNameMatch.Candidate] = [
        .init(name: "Study room", place: nil),
        .init(name: "Living room", place: nil),
        .init(name: "Study Fan", place: "Study room"),
        .init(name: "Study room Curtain", place: "Study room"),
        .init(name: "Main Power", place: "Study room"),
        .init(name: "Living Fan", place: "Living room"),
        .init(name: "Main power", place: "Living room"),
        .init(name: "Café lamp", place: nil),
    ]

    private func names(_ spoken: String) -> [String] {
        SpokenNameMatch.indices(of: spoken, in: home).map { home[$0].name }
    }

    func testRoomWordsAreAllowedInADeviceName() {
        XCTAssertEqual(names("study room fan"), ["Study Fan"])
        XCTAssertEqual(names("Living Room Fan"), ["Living Fan"])
    }

    func testExactNameWinsAndARoomNameStaysTheRoom() {
        XCTAssertEqual(names("study fan"), ["Study Fan"])
        XCTAssertEqual(names("study room"), ["Study room"])
        XCTAssertEqual(names("study room curtain"), ["Study room Curtain"])
        XCTAssertEqual(names("cafe lamp"), ["Café lamp"])
    }

    func testPartOfANameStillListsEveryMatch() {
        XCTAssertEqual(names("fan"), ["Study Fan", "Living Fan"])
    }

    func testTheRoomPicksBetweenTwoDevicesOfTheSameName() {
        XCTAssertEqual(names("main power"), ["Main Power", "Main power"])
        XCTAssertEqual(names("living room main power"), ["Main power"])
    }

    func testAnUnknownWordOrTheWrongRoomMatchesNothing() {
        XCTAssertEqual(names("garage fan"), [])
        XCTAssertEqual(names("study room heater"), [])
        XCTAssertEqual(names("living room curtain"), [])
        XCTAssertEqual(names("room living"), [], "place words alone never pick a device")
        XCTAssertEqual(names("  "), [])
        XCTAssertEqual(names("?!"), [])
    }
}
