import Foundation
import XCTest
@testable import TuyaCloud

/// Room list and device-to-room move (docs/tuya-room-move.md).
final class TuyaRoomMoveTests: XCTestCase {
    private func replies(_ entries: [TuyaJSON]) -> ScriptedTransport {
        ScriptedTransport(responses: entries.map { ScriptedTransport.data(for: $0) })
    }

    private func query(_ request: URLRequest, _ name: String) -> String? {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == name }?.value
    }

    /// The postData JSON of a form-encoded body.
    private func postData(_ request: URLRequest) throws -> TuyaJSON {
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        var components = URLComponents()
        components.percentEncodedQuery = body.replacingOccurrences(of: "+", with: "%20")
        let text = components.queryItems?.first { $0.name == "postData" }?.value ?? ""
        return try TuyaJSON.parse(Data(text.utf8))
    }

    func testMoveSendsTheAndroidRelationSaveFields() async throws {
        let transport = replies([["success": true, "result": true]])
        let client = try makeClient(transport: transport)
        _ = await client.restoreSession(sid: "sid-fake-0123456789")
        try await client.moveDevice(deviceId: "bf01fake", toRoom: 70)

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(query(request, "a"), "thing.m.device.relation.save")
        XCTAssertEqual(query(request, "v"), "1.0")
        XCTAssertNil(query(request, "gid"))
        let body = try postData(request)
        XCTAssertEqual(body["bizId"].stringValue, "bf01fake")
        XCTAssertEqual(body["bizType"].intValue, 6)
        XCTAssertEqual(body["parentId"].intValue, 70)
        XCTAssertEqual(body["parentType"].intValue, 4)
        XCTAssertEqual(body.objectValue?.count, 4)
    }

    func testMoveFalseResultThrowsRoomMoveFailed() async throws {
        let client = try makeClient(transport: replies([["success": true, "result": false]]))
        _ = await client.restoreSession(sid: "sid-fake-0123456789")
        do {
            try await client.moveDevice(deviceId: "bf01fake", toRoom: 70)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? TuyaCloudError)?.code, "ROOM_MOVE_FAILED")
        }
    }

    func testRoomsListsNamedRoomsOfEveryHome() async throws {
        let client = try makeClient(transport: replies([
            ["success": true, "result": [["groupId": 5], ["groupId": 6]]],
            ["success": true, "result": [["id": 70, "name": "Kitchen"], ["id": 71, "name": ""], ["name": "NoId"]]],
            ["success": true, "result": [["id": 80, "name": "Hall"]]]
        ]))
        _ = await client.restoreSession(sid: "sid-fake-0123456789")
        let rooms = try await client.rooms()
        XCTAssertEqual(rooms, [TuyaRoom(id: 70, name: "Kitchen"), TuyaRoom(id: 80, name: "Hall")])
    }

    private func placements(secondRoom: TuyaJSON) async throws -> TuyaRoomPlacements {
        let client = try makeClient(transport: replies([
            ["success": true, "result": [["groupId": 5]]],
            ["success": true, "result": [["id": 70, "name": "Kitchen"], ["id": 71, "name": "Hall"]]],
            ["success": true, "result": ["deviceSortList": [["bizType": 6, "bizId": "a"]]]],
            secondRoom
        ]))
        _ = await client.restoreSession(sid: "sid-fake-0123456789")
        return try await client.roomPlacements()
    }

    func testPlacementsAreCompleteOnlyWhenEveryRoomAnswers() async throws {
        let whole = try await placements(secondRoom: ["success": true, "result": ["deviceSortList": []]])
        XCTAssertEqual(whole, TuyaRoomPlacements(rooms: ["a": "Kitchen"], complete: true))
        let partial = try await placements(secondRoom: ["success": false, "errorCode": "SOME_ROOM_ERROR"])
        XCTAssertEqual(partial, TuyaRoomPlacements(rooms: ["a": "Kitchen"], complete: false))
    }

    func testPlacementsWithoutAReadableHomeAreNotComplete() async throws {
        for homes: TuyaJSON in [[], [["name": "no id"]]] {
            let client = try makeClient(transport: replies([["success": true, "result": homes]]))
            _ = await client.restoreSession(sid: "sid-fake-0123456789")
            let read = try await client.roomPlacements()
            XCTAssertEqual(read, TuyaRoomPlacements(rooms: [:], complete: false))
        }
    }

    func testMergeDropsOnlyWhatACompleteReadLeavesOut() {
        let remembered = ["a": "Hall", "b": "Hall", "removed": "Hall"]
        let whole = TuyaRoomPlacements(rooms: ["a": "Kitchen"], complete: true)
        XCTAssertEqual(whole.merged(over: remembered, listed: ["a", "b"]), ["a": "Kitchen", "removed": "Hall"],
                       "a device no longer on the account keeps its room for when it is added again")
        let partial = TuyaRoomPlacements(rooms: ["a": "Kitchen"], complete: false)
        XCTAssertEqual(partial.merged(over: remembered, listed: ["a", "b"]),
                       ["a": "Kitchen", "b": "Hall", "removed": "Hall"])
    }

    func testRoomsThrowsWhenARoomListFails() async throws {
        let client = try makeClient(transport: replies([
            ["success": true, "result": [["groupId": 5]]],
            ["success": false, "errorCode": "SOME_ROOM_ERROR"]
        ]))
        _ = await client.restoreSession(sid: "sid-fake-0123456789")
        do {
            _ = try await client.rooms()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? TuyaCloudError)?.code, "SOME_ROOM_ERROR")
        }
    }
}
