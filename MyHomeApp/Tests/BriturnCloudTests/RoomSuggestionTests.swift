import XCTest
@testable import BriturnCloud

final class RoomSuggestionTests: XCTestCase {
    private let rooms = ["Dining room", "Guest room", "Living room", "Master room", "Study room"]

    func testOneSharedWordPicksThatRoom() {
        XCTAssertEqual(RoomSuggestion.suggest(groupName: "dining side", rooms: rooms), "Dining room")
        XCTAssertEqual(RoomSuggestion.suggest(groupName: "master back", rooms: rooms), "Master room")
    }

    func testMoreSharedWordsBeatTheSharedWordAllRoomsHave() {
        XCTAssertEqual(RoomSuggestion.suggest(groupName: "guest room 2", rooms: rooms), "Guest room")
        XCTAssertEqual(RoomSuggestion.suggest(groupName: "study room Back", rooms: rooms), "Study room")
        XCTAssertEqual(RoomSuggestion.suggest(groupName: "study room Front", rooms: rooms), "Study room")
    }

    func testCaseAndPunctuationAreIgnored() {
        XCTAssertEqual(RoomSuggestion.suggest(groupName: "LIVING-ROOM, lamp", rooms: rooms), "Living room")
    }

    func testATieSuggestsNothing() {
        XCTAssertNil(RoomSuggestion.suggest(groupName: "room 2", rooms: rooms))
        XCTAssertNil(RoomSuggestion.suggest(groupName: "dining guest", rooms: rooms))
    }

    func testNoSharedWordSuggestsNothing() {
        XCTAssertNil(RoomSuggestion.suggest(groupName: "hallway", rooms: rooms))
        XCTAssertNil(RoomSuggestion.suggest(groupName: "", rooms: rooms))
        XCTAssertNil(RoomSuggestion.suggest(groupName: "dining side", rooms: []))
    }

    func testDuplicateRoomNamesDoNotCountAsATie() {
        XCTAssertEqual(RoomSuggestion.suggest(groupName: "guest lamp", rooms: ["Guest room", "Guest room"]), "Guest room")
    }
}
