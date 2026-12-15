import XCTest
@testable import MyHomeCore

final class HomeEntryQueriesTests: XCTestCase {
    private func device(_ id: String, _ name: String) -> HomeEntry {
        .device(Device(id: id, name: name, ip: "192.0.2.1", version: "3.3", category: "cz", online: true))
    }

    func testTurnOffKeepsOnlyEntriesThatAreOnInOrder() {
        let lamp = device("a", "Lamp"), fan = device("b", "Fan"), plug = device("c", "Plug")
        let onIDs: Set<String> = [lamp.id, plug.id]
        let targets = HomeEntryQueries.entriesToTurnOff(in: [lamp, fan, plug]) { onIDs.contains($0.id) }
        XCTAssertEqual(targets, [lamp, plug])
        XCTAssertTrue(HomeEntryQueries.entriesToTurnOff(in: [fan]) { _ in false }.isEmpty)
    }

    func testDeviceCountCountsLightsInAGroup() {
        let lights = ["x", "y", "z"].map {
            Device(id: $0, name: $0, ip: "", version: nil, category: "briturn", group: "Study", online: true)
        }
        let group = HomeEntry.lightGroup(name: "Study", members: lights)
        XCTAssertEqual(HomeEntryQueries.deviceCount(of: [group, device("a", "Lamp")]), 4)
    }

    func testMatchesIgnoresCaseAndAccentsAndPutsPrefixFirst() {
        let desk = device("a", "Desk Lamp"), lamp = device("b", "Lámpara"), fan = device("c", "Fan")
        let names = [desk.id: "Desk Lamp", lamp.id: "Lámpara", fan.id: "Fan"]
        let hits = HomeEntryQueries.matches([desk, lamp, fan], query: " lamp ") { names[$0.id] ?? "" }
        XCTAssertEqual(hits, [lamp, desk])
    }

    func testEmptyQueryMatchesNothing() {
        let lamp = device("a", "Lamp")
        XCTAssertTrue(HomeEntryQueries.matches([lamp], query: "  ") { _ in "Lamp" }.isEmpty)
    }
}
