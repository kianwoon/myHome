import XCTest
@testable import BriturnCloud
@testable import MyHomeCore

/// The add-device cloud calls: paths, body keys and reply parsing, on the shared fake transport.
final class BriturnAddCloudTests: XCTestCase {
    private var clock: (Int, [String: Any]) { (200, ["code": 0, "data": ["time": 1_700_000_000]]) }
    private func reply(_ data: Any) -> (Int, [String: Any]) { (200, ["code": 0, "data": data]) }

    private func client(_ replies: [(Int, [String: Any])]) -> (BriturnCloudClient, MockTransport) {
        let storage = MemorySessions()
        storage.session = BriturnCloudSession(
            account: BriturnCloudAccount(maskedEmail: "t…@example.invalid", region: .us, signedInAt: Date()),
            token: "TEST_TOKEN", apiURL: URL(string: "https://app-us.briturn.net")!)
        let transport = MockTransport(replies)
        return (BriturnCloudClient(transport: transport, storage: storage,
                                   now: { Date(timeIntervalSince1970: 1_700_000_005) }), transport)
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private var fields: BriturnAddFields {
        BriturnAddFields(homeID: 7, name: "LEDnetWF-test", mac: "AA:BB:CC:00:11:22", productID: 95, uuid: "u1",
                         extra: ["moduleId": "M1", "version": 3, "aesVer": 1, "iconFlag": 2, "firmwareVer": 10])
    }

    func testBindStateIsAReadOnlyPostWithEntityTypeUuidAndMac() async throws {
        let (client, transport) = client([clock, reply(true)])
        let state = try await client.bindState(entityType: "TCP_WF", uuid: "u1", mac: "AA:BB:CC:00:11:22")
        XCTAssertEqual(state, .bound)
        let requests = await transport.captured()
        XCTAssertEqual(requests.last?.url?.path, "/app/device/bind/state")
        XCTAssertEqual(requests.last?.httpMethod, "POST")
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "token"), "TEST_TOKEN")
        let sent = try body(try XCTUnwrap(requests.last))
        XCTAssertEqual(Set(sent.keys), ["entityType", "uuid", "macAddress"])
    }

    func testBindStateOmitsUnknownUuidAndReportsUnexpectedShapes() async throws {
        XCTAssertEqual(Set(BriturnAddBody.bindState(entityType: "BLE", uuid: nil, mac: "m").keys), ["entityType", "macAddress"])
        XCTAssertEqual(BriturnCloudClient.parseBindState(false), .unbound)
        XCTAssertEqual(BriturnCloudClient.parseBindState(["bound": true]), .bound)
        XCTAssertEqual(BriturnCloudClient.parseBindState(["x": "y"]), .unknown(shape: "object keys=x"))
        XCTAssertEqual(BriturnCloudClient.parseBindState(nil), .unknown(shape: "missing"))
    }

    func testWifiServersReturnsOnlyTheStringValues() async throws {
        let (client, transport) = client([clock, reply(["server": "192.0.2.5,8080", "serverOld": "192.0.2.6,8081", "n": 3])])
        let servers = try await client.wifiServers()
        XCTAssertEqual(servers.values, ["server": "192.0.2.5,8080", "serverOld": "192.0.2.6,8081"])
        let requests = await transport.captured()
        XCTAssertEqual(requests.last?.url?.path, "/app/device/wifi/server")
    }

    func testWifiAddBodyAndOnlinePoll() async throws {
        let (client, transport) = client([clock, reply(["online": false, "deviceId": 11])])
        let result = try await client.addWifiLight(fields)
        XCTAssertEqual(result.online, false)
        XCTAssertEqual(result.deviceID, 11)
        let requests = await transport.captured()
        XCTAssertEqual(requests.last?.url?.path, "/app/device/wifi/add")
        let sent = try body(try XCTUnwrap(requests.last))
        XCTAssertEqual(Set(sent.keys), ["homeId", "name", "entityType", "macAddress", "productId", "uuid",
                                        "moduleId", "version", "aesVer", "iconFlag", "firmwareVer"])
        XCTAssertEqual(sent["entityType"] as? String, "TCP_WF")
        XCTAssertEqual(sent["homeId"] as? Int, 7)
        XCTAssertEqual(sent["productId"] as? Int, 95)
        XCTAssertEqual(sent["version"] as? Int, 3)
    }

    func testBluetoothAddBodyCarriesEntityTypeBleAndEncryptType() async throws {
        let (client, transport) = client([clock, reply(["deviceId": 12, "homeDisplayOrder": 1])])
        let result = try await client.addBluetoothLight(fields, encryptType: BriturnAddEndpoint.encryptTypeBleOnly)
        XCTAssertEqual(result.deviceID, 12)
        XCTAssertNil(result.online)
        let requests = await transport.captured()
        XCTAssertEqual(requests.last?.url?.path, "/app/device/ble/add")
        let sent = try body(try XCTUnwrap(requests.last))
        XCTAssertEqual(sent["entityType"] as? String, "BLE")
        XCTAssertEqual(sent["encryptType"] as? String, "TYPE_2")
        XCTAssertEqual(result.keys, ["deviceId", "homeDisplayOrder"])
    }

    func testFirstHomeIDReadsTheHomeList() async throws {
        let (client, transport) = client([clock, reply([["homeId": 42], ["homeId": 43]])])
        let id = try await client.firstHomeID()
        XCTAssertEqual(id, 42)
        let requests = await transport.captured()
        XCTAssertEqual(requests.last?.url?.path, "/app/home/list")
    }

    func testServerRefusalSurfacesTheNumericCodeOnly() async throws {
        let (client, _) = client([clock, (200, ["code": 5021, "msg": "DO_NOT_EXPOSE"])])
        do {
            _ = try await client.addBluetoothLight(fields, encryptType: "TYPE_1")
            XCTFail("expected a refusal")
        } catch let error as BriturnCloudError {
            XCTAssertEqual(error.code, "SERVER_5021")
        }
    }
}
