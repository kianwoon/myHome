import Foundation
import XCTest
@testable import BriturnCloud
@testable import MyHomeCore

final class BriturnCloudDeviceTests: XCTestCase {
    private let stateHex = "815f24611050000000380a000f16"
    private func item(id: Int = 1, mac: String = "AABBCCDDEEFF", online: Bool = true) -> [String: Any] {
        ["deviceId": id, "entityType": "TCP_WF", "productId": 95, "macAddress": mac,
         "name": "Cloud Fixture", "entityData": ["online": online],
         "functionList": ["POWER", "RGB", "CCT"].map { ["function": $0] }]
    }
    private func storage() -> MemorySessions {
        let storage = MemorySessions()
        storage.session = BriturnCloudSession(account: BriturnCloudAccount(maskedEmail: "t…@example.invalid", region: .us, signedInAt: Date()),
                                              token: "TEST_OLD", apiURL: URL(string: "https://app-us.briturn.net")!)
        return storage
    }
    private var config: (Int, [String: Any]) { (200, ["code": 0, "data": ["time": 1700000000]]) }
    private func reply(_ data: Any) -> (Int, [String: Any]) { (200, ["code": 0, "data": data]) }

    func testProbeStripsSensitiveKeysRecursively() throws {
        let raw: [String: Any] = ["data": [["groupId": 1, "userToken": "x", "nested": ["Email": "a", "roomName": "Den"]]],
                                  "sessionId": "s", "PASSWORD": "p", "clientSecret": "c"]
        let clean = DeviceStore.strippingSensitiveKeys(raw) as? [String: Any]
        XCTAssertEqual(Set(clean?.keys.map { $0 } ?? []), ["data"])
        let entry = (clean?["data"] as? [[String: Any]])?.first
        XCTAssertEqual(Set(entry?.keys.map { $0 } ?? []), ["groupId", "nested"])
        XCTAssertEqual((entry?["nested"] as? [String: Any])?.keys.sorted(), ["roomName"])
    }

    func testMembershipSummaryUnionsKeysAndMasksIdentity() {
        let items: [[String: Any]] = [
            ["deviceId": 123456789, "macAddress": "AABBCCDDEEFF", "name": "A", "entityData": ["online": true]],
            ["deviceId": 987654321, "groupId": 42, "roomId": 7, "entityData": ["meshId": 5, "bright": 1]]]
        let summary = BriturnCloudClient.membershipSummary(items)
        XCTAssertEqual(summary["count"] as? Int, 2)
        XCTAssertEqual(summary["topLevelKeys"] as? [String], ["deviceId", "entityData", "groupId", "macAddress", "name", "roomId"])
        XCTAssertEqual(summary["entityDataKeys"] as? [String], ["bright", "meshId", "online"])
        let rows = summary["membershipValues"] as? [[String: Any]]
        XCTAssertEqual(rows?.count, 1)
        XCTAssertEqual(rows?[0]["device"] as? String, "…4321")
        XCTAssertEqual(rows?[0]["groupId"] as? Int, 42)
        XCTAssertEqual(rows?[0]["entityData.meshId"] as? Int, 5)
        XCTAssertNil(rows?[0]["deviceId"])
    }

    func testMACMergeKeepsLocalTransportAndGroupsWithoutDuplicates() throws {
        let cloud = try BriturnCloudDevice(json: item(), homeID: 7)
        let local = Device(id: "briturn-aabbccddeeff", name: "Old", ip: "192.0.2.10", version: "1", category: "briturn", group: "Study", online: true)
        let unrelated = Device(id: "tuya-test", name: "Tuya", ip: "192.0.2.11", version: "3.3", category: "cz", online: true)
        let merged = BriturnCloudDevice.merge(local: [local, unrelated], cloud: [cloud])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].name, "Cloud Fixture")
        XCTAssertEqual(merged[0].ip, local.ip)
        XCTAssertEqual(merged[0].group, "Study")
        XCTAssertEqual(merged[1], unrelated)
        let cloudOnly = BriturnCloudDevice.merge(local: [], cloud: [cloud])
        XCTAssertEqual(cloudOnly[0].id, local.id)
        XCTAssertEqual(cloudOnly[0].ip, "")
    }

    func testStatusParserChecksLengthPowerAndChecksum() {
        let state = BriturnCloudPackets.parseState(stateHex)
        XCTAssertNotNil(state)
        XCTAssertEqual(state?.on, false)
        XCTAssertEqual(state?.firmware, 10)
        XCTAssertEqual(state?.w, 56)
        XCTAssertNil(BriturnCloudPackets.parseState(String(stateHex.dropLast()) + "0"))
        XCTAssertNil(BriturnCloudPackets.parseState("ea8102005f0a246101500f000000001600000000"))
        XCTAssertNil(BriturnCloudPackets.parseState("not-hex"))
    }

    func testVerifiedPowerHSVAndCCTPackets() throws {
        let state = try XCTUnwrap(BriturnCloudPackets.parseState(stateHex))
        let functions: Set<String> = ["POWER", "RGB", "CCT"]
        let packets = try BriturnCloudPackets.commands(state: state, functions: functions, on: true,
                                                      color: (255, 0, 0), brightness: 50, white: false, cct: nil)
        XCTAssertEqual(BriturnCloudPackets.hex(packets[0]), "3B23000000000000000000005E")
        XCTAssertEqual(Array(packets[1].prefix(5)), [0x3B, 0xA1, 0, 100, 50])
        for packet in packets { XCTAssertEqual(packet.count, 13); XCTAssertEqual(packet.dropLast().reduce(0) { $0 + Int($1) } & 255, Int(packet.last!)) }
        let cct = try BriturnCloudPackets.commands(state: state, functions: functions, on: nil,
                                                  color: nil, brightness: 75, white: true, cct: 40)
        XCTAssertEqual(Array(cct[0].prefix(7)), [0x3B, 0xB1, 0, 0, 0, 40, 75])
        XCTAssertThrowsError(try BriturnCloudPackets.commands(state: state, functions: ["POWER"], on: nil, color: (255, 0, 0), brightness: nil, white: false, cct: nil))
    }

    func testSyncRotatesTokenBeforeNextRequestAndLoadsHomes() async throws {
        let storage = storage()
        let transport = MockTransport([config, (200, ["code": 0, "token": "TEST_NEW", "data": [["homeId": 7]]]), reply([item()])])
        let client = BriturnCloudClient(transport: transport, storage: storage)
        let devices = try await client.syncDevices()
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices[0].homeID, 7)
        let requests = await transport.captured()
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "token"), "TEST_OLD")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "token"), "TEST_NEW")
        XCTAssertEqual(storage.session?.token, "TEST_NEW")
        let body = try JSONSerialization.jsonObject(with: requests[2].httpBody!) as! [String: Int]
        XCTAssertEqual(body, ["homeId": 7])
    }

    func testGroupControlQueriesThenSendsBatchThenReadsActualState() async throws {
        let storage = storage()
        let a = try BriturnCloudDevice(json: item(), homeID: 7)
        let b = try BriturnCloudDevice(json: item(id: 2, mac: "112233445566"), homeID: 7)
        let states: [[String: Any]] = [["id": 1, "state": stateHex], ["id": 2, "state": stateHex]]
        let transport = MockTransport([config, reply(states), reply([]), reply(states)])
        let client = BriturnCloudClient(transport: transport, storage: storage)
        let result = try await client.control(devices: [a, b], on: false)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[a.canonicalID]?.on, false)
        let requests = await transport.captured()
        let bodies = try requests.dropFirst().map { try JSONSerialization.jsonObject(with: $0.httpBody!) as! [String: Any] }
        XCTAssertEqual(bodies.compactMap { $0["type"] as? String }, ["device.quest", "device.hex", "device.quest"])
        let commands = bodies[1]["body"] as! [[String: Any]]
        XCTAssertEqual(commands.count, 2)
        XCTAssertTrue(commands.allSatisfy { $0["value"] as? String == "3B24000000000000000000005F" })
    }

    /// The state reply of a light that is on, at the given firmware.
    private func litHex(firmware: UInt8 = 10) -> String {
        let bytes: [UInt8] = [0x81, 0x5F, 0x23, 0x61, 0x10, 0x50, 0, 0, 0, 0x38, firmware, 0, 0x0F]
        return BriturnCloudPackets.hex(bytes + [UInt8(bytes.reduce(0) { $0 + Int($1) } & 255)])
    }

    func testOnlyIfOnSendsNothingToALightThePreReadShowsOff() async throws {
        let lit = try BriturnCloudDevice(json: item(), homeID: 7)
        let off = try BriturnCloudDevice(json: item(id: 2, mac: "112233445566"), homeID: 7)
        let before: [[String: Any]] = [["id": 1, "state": litHex()], ["id": 2, "state": stateHex]]
        let transport = MockTransport([config, reply(before), reply([]), reply([before[0]])])
        let client = BriturnCloudClient(transport: transport, storage: storage())
        let result = try await client.control(devices: [lit, off], brightness: 40, onlyIfOn: true)
        XCTAssertEqual(result[lit.canonicalID]?.on, true)
        XCTAssertEqual(result[off.canonicalID]?.on, false)
        let bodies = try await transport.captured().dropFirst().map { try JSONSerialization.jsonObject(with: $0.httpBody!) as! [String: Any] }
        XCTAssertEqual(bodies.compactMap { $0["type"] as? String }, ["device.quest", "device.hex", "device.quest"])
        XCTAssertEqual((bodies[1]["body"] as! [[String: Any]]).compactMap { $0["id"] as? Int }, [1])
    }

    func testOnlyIfOnWithEveryLightOffSendsNoCommand() async throws {
        let off = try BriturnCloudDevice(json: item(), homeID: 7)
        let transport = MockTransport([config, reply([["id": 1, "state": stateHex]])])
        let client = BriturnCloudClient(transport: transport, storage: storage())
        let result = try await client.control(devices: [off], brightness: 40, onlyIfOn: true)
        XCTAssertEqual(result[off.canonicalID]?.on, false)
        let count = await transport.captured().count
        XCTAssertEqual(count, 2)
    }

    func testOnlyIfOnLeavesOutALightThatCannotTakeTheChange() async throws {
        let good = try BriturnCloudDevice(json: item(), homeID: 7)
        let old = try BriturnCloudDevice(json: item(id: 2, mac: "112233445566"), homeID: 7)
        let before: [[String: Any]] = [["id": 1, "state": litHex()], ["id": 2, "state": litHex(firmware: 9)]]
        let transport = MockTransport([config, reply(before), reply([]), reply([before[0]])])
        let client = BriturnCloudClient(transport: transport, storage: storage())
        let result = try await client.control(devices: [good, old], brightness: 40, onlyIfOn: true)
        XCTAssertEqual(Array(result.keys), [good.canonicalID])
    }

    func testPowerWithKnownStateSkipsPreReadButColourStillReads() async throws {
        let a = try BriturnCloudDevice(json: item(), homeID: 7)
        let states: [[String: Any]] = [["id": 1, "state": stateHex]]
        let transport = MockTransport([config, reply(states), reply([]), reply(states), reply(states), reply([]), reply(states)])
        let client = BriturnCloudClient(transport: transport, storage: storage())
        let known = try await client.queryStates(devices: [a])
        _ = try await client.control(devices: [a], on: false, knownStates: known)
        var bodies = try await transport.captured().dropFirst().map { try JSONSerialization.jsonObject(with: $0.httpBody!) as! [String: Any] }
        // queryStates, then power: send + read-back only (no pre-read).
        XCTAssertEqual(bodies.compactMap { $0["type"] as? String }, ["device.quest", "device.hex", "device.quest"])
        _ = try await client.control(devices: [a], brightness: 50, knownStates: known)
        bodies = try await transport.captured().dropFirst(4).map { try JSONSerialization.jsonObject(with: $0.httpBody!) as! [String: Any] }
        // A non-power change still reads the light first.
        XCTAssertEqual(bodies.compactMap { $0["type"] as? String }.first, "device.quest")
    }

    func testBluetoothOnlyLightIsALightButNeverReadOrSentThroughTheCloud() async throws {
        var json = item(id: 3, mac: "0865F0000003")
        json["entityType"] = "BLE"
        let ble = try BriturnCloudDevice(json: json, homeID: 7)
        let wifi = try BriturnCloudDevice(json: item(), homeID: 7)
        XCTAssertTrue(ble.supportsLighting)
        XCTAssertTrue(ble.isBluetoothOnly)
        let states: [[String: Any]] = [["id": 1, "state": stateHex]]
        let transport = MockTransport([config, reply(states)])
        let client = BriturnCloudClient(transport: transport, storage: storage())
        let read = try await client.queryStates(devices: [ble, wifi])
        XCTAssertEqual(Set(read.keys), [wifi.canonicalID])
        let body = try JSONSerialization.jsonObject(with: await transport.captured()[1].httpBody!) as! [String: Any]
        XCTAssertEqual((body["body"] as! [[String: Any]]).count, 1)
        do {
            _ = try await client.control(devices: [ble], on: true)
            XCTFail("a Bluetooth-only light must not be sent through the cloud")
        } catch BriturnCloudError.deviceOffline {}
        let sentAfter = await transport.captured().count
        XCTAssertEqual(sentAfter, 2)
    }

    func testOfflineMemberDoesNotBlockReachableGroupMember() async throws {
        let a = try BriturnCloudDevice(json: item(), homeID: 7)
        let b = try BriturnCloudDevice(json: item(id: 2, mac: "112233445566"), homeID: 7)
        let transport = MockTransport([config, reply([["id": 1, "state": stateHex]]), reply([]), reply([["id": 1, "state": stateHex]])])
        let client = BriturnCloudClient(transport: transport, storage: storage())
        let result = try await client.control(devices: [a, b], on: false)
        XCTAssertEqual(Set(result.keys), [a.canonicalID])
        let requests = await transport.captured()
        let body = try JSONSerialization.jsonObject(with: requests[2].httpBody!) as! [String: Any]
        XCTAssertEqual((body["body"] as! [[String: Any]]).count, 1)
    }

    func testAcknowledgementWithoutRequestedPowerChangeIsNotSuccess() async throws {
        let device = try BriturnCloudDevice(json: item(), homeID: 7)
        let states: [[String: Any]] = [["id": 1, "state": stateHex]]
        let client = BriturnCloudClient(transport: MockTransport([config, reply(states), reply([]), reply(states)]), storage: storage())
        do {
            _ = try await client.control(devices: [device], on: true)
            XCTFail("An HTTP acknowledgement with unchanged power must not count as success")
        } catch BriturnCloudError.commandUnconfirmed { }
    }

    func testUnauthorizedClearsSessionAndSignedOutSyncReturnsNoDevices() async throws {
        let storage = storage()
        let transport = MockTransport([config, (401, [:])])
        let client = BriturnCloudClient(transport: transport, storage: storage)
        do { _ = try await client.syncDevices(); XCTFail("Expected expiry") }
        catch BriturnCloudError.unauthorized { }
        XCTAssertNil(storage.session)
        let devices = try await client.syncDevices()
        XCTAssertTrue(devices.isEmpty)
    }
}

final class BriturnCloudGroupTests: XCTestCase {
    private func cloud(_ id: Int, mac: String, group: String?) throws -> BriturnCloudDevice {
        var d = try BriturnCloudDevice(json: ["deviceId": id, "entityType": "TCP_WF", "productId": 95, "macAddress": mac,
                                              "name": "C\(id)"], homeID: 1)
        d.groupName = group
        return d
    }

    func testRelationResolvesGroupNames() {
        let groups: [String: Any] = ["data": [["groupId": 10, "name": "study room Front"], ["groupId": 11, "name": " "], ["bad": 1]]]
        let relation: [String: Any] = ["data": ["group": [["id": 10, "children": [["id": 1], ["id": 2], ["x": 3]]],
                                                          ["id": 11, "children": [["id": 4]]],
                                                          ["id": 99, "children": [["id": 5]]]], "sig": []]]
        let result = BriturnCloudClient.resolveGroupNames(groupList: groups, relation: relation)
        XCTAssertEqual(result, [1: "study room Front", 2: "study room Front"])
        XCTAssertTrue(BriturnCloudClient.resolveGroupNames(groupList: ["data": "odd"], relation: ["data": []]).isEmpty)
    }

    func testCloudGroupOverridesBridgeGroupAndBridgeOnlyLightStays() throws {
        let local = [Device(id: "briturn-aabbccddeeff", name: "L", ip: "10.0.0.2", version: "3.3", category: "briturn", group: "guess 1", online: true),
                     Device(id: "briturn-112233445566", name: "Orphan", ip: "10.0.0.3", version: "3.3", category: "briturn", group: "den", online: true)]
        let merged = BriturnCloudDevice.merge(local: local, cloud: [try cloud(1, mac: "AABBCCDDEEFF", group: "guest room 1"),
                                                                     try cloud(2, mac: "99AABBCCDDEE", group: "hall")])
        XCTAssertEqual(merged.first { $0.id == "briturn-aabbccddeeff" }?.group, "guest room 1")
        XCTAssertEqual(merged.first { $0.id == "briturn-aabbccddeeff" }?.ip, "10.0.0.2")
        XCTAssertEqual(merged.first { $0.id == "briturn-112233445566" }?.group, "den")
        XCTAssertEqual(merged.first { $0.id == "briturn-99aabbccddee" }?.group, "hall")
    }
}
