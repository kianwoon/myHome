import XCTest
@testable import BriturnCloud

final class BriturnGroupTests: XCTestCase {
    func testCreateBodyHasExactlyTheCloudKeys() {
        let body = BriturnGroupBody.create(homeID: 7, name: "Hall", deviceIDs: [11, 12], icon: "enum://group_fake")
        XCTAssertEqual(Set(body.keys), ["name", "homeId", "entityType", "ids", "icon", "resUrl"])
        XCTAssertEqual(body["name"] as? String, "Hall")
        XCTAssertEqual(body["homeId"] as? Int, 7)
        XCTAssertEqual(body["entityType"] as? String, "TCP_WF")
        XCTAssertEqual(body["ids"] as? [Int], [11, 12])
        XCTAssertEqual(body["icon"] as? String, "enum://group_fake")
        XCTAssertEqual(body["resUrl"] as? String, "")
    }

    func testUpdateAndDismissBodies() {
        let update = BriturnGroupBody.update(homeID: 7, groupID: 5, deviceIDs: [1, 2, 3])
        XCTAssertEqual(Set(update.keys), ["homeId", "groupId", "ids"])
        XCTAssertEqual(update["ids"] as? [Int], [1, 2, 3])
        XCTAssertEqual(update["groupId"] as? Int, 5)
        let dismiss = BriturnGroupBody.dismiss(homeID: 7, groupID: 5)
        XCTAssertEqual(Set(dismiss.keys), ["groupId", "homeId"])
        XCTAssertEqual(dismiss["groupId"] as? Int, 5)
        XCTAssertEqual(dismiss["homeId"] as? Int, 7)
    }

    func testMembershipParserJoinsGroupsAndRelations() {
        let list: [String: Any] = ["data": [["groupId": 10, "name": " Hall ", "entityType": "TCP_WF", "icon": "enum://group_fake", "resUrl": ""],
                                            ["groupId": 11, "name": "Den"], ["name": "no id"], ["groupId": 12, "name": "Empty"]]]
        let relation: [String: Any] = ["data": ["group": [["id": 10, "children": [["id": 1], ["id": 2], ["id": 1], ["x": 9]]],
                                                          ["id": 11, "children": [["id": 3]]],
                                                          ["id": 99, "children": [["id": 4]]]]]]
        let groups = BriturnCloudClient.parseGroups(groupList: list, relation: relation)
        XCTAssertEqual(groups, [BriturnCloudGroup(id: 10, name: "Hall", deviceIDs: [1, 2]),
                                BriturnCloudGroup(id: 11, name: "Den", deviceIDs: [3]),
                                BriturnCloudGroup(id: 12, name: "Empty", deviceIDs: [])])
        let byDevice = BriturnCloudClient.resolveGroups(groups)
        XCTAssertEqual(byDevice[2]?.id, 10)
        XCTAssertEqual(byDevice[3]?.name, "Den")
        XCTAssertNil(byDevice[4])
    }

    func testMembershipParserToleratesOddShapes() {
        XCTAssertTrue(BriturnCloudClient.parseGroups(groupList: ["data": "odd"], relation: ["data": []]).isEmpty)
        XCTAssertTrue(BriturnCloudClient.parseGroups(groupList: [:], relation: [:]).isEmpty)
    }

    func testCreateReplyParsing() {
        XCTAssertEqual(BriturnCloudClient.parseCreatedGroupID(["code": 0, "data": 42]), 42)
        XCTAssertEqual(BriturnCloudClient.parseCreatedGroupID(["data": ["groupId": 43]]), 43)
        XCTAssertNil(BriturnCloudClient.parseCreatedGroupID(["code": 0]))
        XCTAssertNil(BriturnCloudClient.parseCreatedGroupID(["data": true]))
        XCTAssertNil(BriturnCloudClient.parseCreatedGroupID(["data": ["other": 1]]))
    }

    func testGroupsConfigRejectsBlankIcon() throws {
        XCTAssertNoThrow(try BriturnGroupsConfig(defaultIcon: "enum://group_fake").validate())
        XCTAssertThrowsError(try BriturnGroupsConfig(defaultIcon: "  ").validate())
    }

    func testDeviceKeepsGroupIDThroughCodable() throws {
        var device = try BriturnCloudDevice(json: ["deviceId": 1, "entityType": "TCP_WF", "productId": 95], homeID: 7)
        device.groupName = "Hall"
        device.groupID = 10
        let decoded = try JSONDecoder().decode(BriturnCloudDevice.self, from: JSONEncoder().encode(device))
        XCTAssertEqual(decoded.groupID, 10)
        XCTAssertEqual(decoded, device)
    }
}
