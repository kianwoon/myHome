import XCTest
@testable import MyHomeCore

final class HomeLayoutTests: XCTestCase {
    private let layout = HomeLayout(groupedLightCategories: ["Glow"], speakerCategories: ["Spk"])

    private func device(_ id: String, name: String = "thing", category: String, group: String? = nil, room: String = "") -> Device {
        Device(id: id, name: name, ip: "192.0.2.1", version: "3.3", category: category, group: group, online: true, room: room)
    }

    func testGroupedLightsCollapseIntoOneGroupPerNameMembersSortedById() {
        let devices = [
            device("c", category: "glow", group: "desk"),
            device("a", category: "GLOW", group: "desk"),
            device("b", category: "glow", group: "shelf"),
            device("z", category: "cz")
        ]
        let entries = layout.entries(devices)
        let groups = entries.compactMap { entry -> (String, [String])? in
            if case .lightGroup(let name, let members) = entry { return (name, members.map(\.id)) }
            return nil
        }
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first { $0.0 == "desk" }?.1, ["a", "c"])
        XCTAssertEqual(groups.first { $0.0 == "shelf" }?.1, ["b"])
        XCTAssertEqual(entries.count, 3)
    }

    func testGroupedLightWithNoGroupStaysADevice() {
        let entries = layout.entries([device("a", category: "glow"), device("b", category: "glow", group: "  ")])
        XCTAssertEqual(entries.map(\.id), ["device:a", "device:b"])
    }

    func testEntryRoomIsTheRoomMembersAgreeOn() {
        let agree = HomeEntry.lightGroup(name: "g", members: [device("a", category: "glow", room: "Study"),
                                                              device("b", category: "glow", room: " Study ")])
        let disagree = HomeEntry.lightGroup(name: "g", members: [device("a", category: "glow", room: "Study"),
                                                                 device("b", category: "glow", room: "Guest")])
        let empty = HomeEntry.lightGroup(name: "g", members: [])
        XCTAssertEqual(agree.room, "Study")
        XCTAssertNil(disagree.room)
        XCTAssertNil(empty.room)
        XCTAssertNil(HomeEntry.device(device("a", category: "cz")).room)
    }

    func testRoomsIncludeRoomsOnlyLightsHaveSortedIgnoringCase() {
        let devices = [
            device("p", category: "cz", room: "kitchen"),
            device("l1", category: "glow", group: "g", room: "Attic"),
            device("l2", category: "glow", group: "g", room: "Attic"),
            device("x", category: "cz")
        ]
        XCTAssertEqual(layout.rooms(devices), ["Attic", "kitchen"])
    }

    func testSectionsFollowDisplayOrderAndDropEmptyOnes() {
        let entries = layout.entries([
            device("s", category: "spk"),
            device("p", category: "cz"),
            device("f", category: "fs"),
            device("l", category: "glow", group: "g")
        ])
        XCTAssertEqual(layout.sections(entries).map(\.section), [.lights, .power, .fanAndCurtain, .speakers])
        XCTAssertTrue(layout.sections([]).isEmpty)
    }

    func testSectionForEachDeviceKindAndSpeakerCategory() {
        XCTAssertEqual(layout.section(for: device("a", category: "dj")), .lights)
        XCTAssertEqual(layout.section(for: device("a", category: "glow")), .lights)
        XCTAssertEqual(layout.section(for: device("a", category: "cz")), .power)
        XCTAssertEqual(layout.section(for: device("a", category: "fs")), .fanAndCurtain)
        XCTAssertEqual(layout.section(for: device("a", category: "cl")), .fanAndCurtain)
        XCTAssertEqual(layout.section(for: device("a", category: "wsdcg")), .climate)
        XCTAssertEqual(layout.section(for: device("a", name: "air purifier", category: "")), .climate)
        XCTAssertEqual(layout.section(for: device("a", category: "kef")), .speakers)
        XCTAssertEqual(layout.section(for: device("a", category: "SPK")), .speakers)
        XCTAssertEqual(layout.section(for: device("a", name: "rice cooker", category: "")), .other)
        XCTAssertEqual(layout.section(for: device("a", name: "mystery", category: "")), .other)
        XCTAssertEqual(layout.section(for: HomeEntry.lightGroup(name: "g", members: [])), .lights)
    }

    func testUnassignedLightGroupsAreGroupsWithoutAnAgreedRoom() {
        let devices = [
            device("a", category: "glow", group: "placed", room: "Study"),
            device("b", category: "glow", group: "split", room: "Study"),
            device("c", category: "glow", group: "split", room: "Guest"),
            device("d", category: "glow", group: "none"),
            device("e", category: "cz")
        ]
        XCTAssertEqual(layout.unassignedLightGroups(devices).map(\.id), ["group:none", "group:split"])
    }

    func testRoomSummaryCountsByKindAndPluralises() {
        XCTAssertEqual(RoomSummary.text(for: [.light, .light, .light, .light, .fan, .fan, .plug]), "4 lights · 2 fans · 1 plug")
        XCTAssertEqual(RoomSummary.text(for: [.curtain, .plug, .light]), "1 light · 1 plug · 1 curtain")
        XCTAssertEqual(RoomSummary.text(for: [.unknown, .unknown]), "2 other devices")
        XCTAssertEqual(RoomSummary.text(for: [DeviceKind]()), "No devices")
        XCTAssertEqual(RoomSummary.text(for: [device("a", category: "cz"), device("b", category: "fs")]), "1 fan · 1 plug")
    }
}
