import XCTest
@testable import BriturnCloud
@testable import MyHomeCore

/// "Remove & reset": the cloud call's path, body and error surfacing, on the shared fake transport.
final class BriturnResetCloudTests: XCTestCase {
    private var clock: (Int, [String: Any]) { (200, ["code": 0, "data": ["time": 1_700_000_000]]) }

    private func client(_ replies: [(Int, [String: Any])]) -> (BriturnCloudClient, MockTransport) {
        let storage = MemorySessions()
        storage.session = BriturnCloudSession(
            account: BriturnCloudAccount(maskedEmail: "t…@example.invalid", region: .us, signedInAt: Date()),
            token: "TEST_TOKEN", apiURL: URL(string: "https://app-us.briturn.net")!)
        let transport = MockTransport(replies)
        return (BriturnCloudClient(transport: transport, storage: storage,
                                   now: { Date(timeIntervalSince1970: 1_700_000_005) }), transport)
    }

    private func makeDevice() throws -> BriturnCloudDevice {
        try BriturnCloudDevice(json: ["deviceId": 11, "entityType": "TCP_WF", "productId": 95, "name": "Lamp"], homeID: 7)
    }

    func testResetPostsDeviceIdAndHomeIdAsNumbers() async throws {
        let (client, transport) = client([clock, (200, ["code": 0, "data": true])])
        try await client.resetDevice(makeDevice())
        let requests = await transport.captured()
        XCTAssertEqual(requests.last?.url?.path, "/app/device/reset")
        XCTAssertEqual(requests.last?.httpMethod, "POST")
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(requests.last?.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(sent.keys), ["deviceId", "homeId"])
        XCTAssertEqual(sent["deviceId"] as? Int, 11)
        XCTAssertEqual(sent["homeId"] as? Int, 7)
    }

    func testResetServerErrorThrows() async throws {
        let (client, _) = client([clock, (200, ["code": 5021, "msg": "DO_NOT_EXPOSE"])])
        do {
            try await client.resetDevice(makeDevice())
            XCTFail("expected a refusal")
        } catch let error as BriturnCloudError {
            XCTAssertEqual(error.code, "SERVER_5021")
        }
    }
}
