import Foundation
import XCTest
@testable import TuyaCloud

/// The cloud calls behind "Connect to Wi-Fi" (docs/tuya-ble-activation.md section 11). Fake values only.
final class TuyaWifiCloudTests: XCTestCase {
    private func replies(_ entries: [TuyaJSON]) -> ScriptedTransport {
        ScriptedTransport(responses: entries.map { ScriptedTransport.data(for: $0) })
    }

    private func query(_ request: URLRequest, _ name: String) -> String? {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == name }?.value
    }

    private func postData(_ request: URLRequest) throws -> TuyaJSON {
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        var components = URLComponents()
        components.percentEncodedQuery = body.replacingOccurrences(of: "+", with: "%20")
        let text = components.queryItems?.first { $0.name == "postData" }?.value ?? ""
        return try TuyaJSON.parse(Data(text.utf8))
    }

    private func signedIn(_ transport: ScriptedTransport) async throws -> TuyaCloudClient {
        let client = try makeClient(transport: transport)
        _ = await client.restoreSession(sid: "sid-fake-0123456789")
        return client
    }

    func testEnvSecketReadsTheSecketFieldWithEnvGet() async throws {
        let transport = replies([["success": true, "result": ["env": "prod", "secket": "fake-secket-0123"]]])
        let client = try await signedIn(transport)
        let secket = try await client.wifiEnvSecket()
        XCTAssertEqual(secket, "fake-secket-0123")
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(query(request, "a"), "thing.m.env.get")
        XCTAssertEqual(query(request, "v"), "1.0")
    }

    func testEnvSecketMissingFieldIsABadResponse() async throws {
        let client = try await signedIn(replies([["success": true, "result": ["env": "prod"]]]))
        do {
            _ = try await client.wifiEnvSecket()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? TuyaCloudError)?.code, TuyaCloudError.badResponse().code)
        }
    }

    func testSecurityConfigSendsTheLevelAndReturnsTheObject() async throws {
        let config: TuyaJSON = ["code": "fake-code", "pub": "fake-pub", "url0": "https://example.invalid/a/b"]
        let transport = replies([["success": true, "result": config]])
        let client = try await signedIn(transport)
        let result = try await client.securityConfig(level: 0)
        XCTAssertEqual(result, config)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(query(request, "a"), "thing.m.device.security.config")
        XCTAssertEqual(query(request, "v"), "1.0")
        let body = try postData(request)
        XCTAssertEqual(body["securityLevel"].intValue, 0)
        XCTAssertEqual(body.objectValue?.count, 1)
    }

    func testSecurityConfigAcceptsAStringThatHoldsAnObject() async throws {
        let client = try await signedIn(replies([["success": true, "result": "{\"code\":\"fake-code\"}"]]))
        let result = try await client.securityConfig(level: 1)
        XCTAssertEqual(result["code"].stringValue, "fake-code")
    }

    func testSecurityConfigRejectsANonObject() async throws {
        let client = try await signedIn(replies([["success": true, "result": "not json"]]))
        do {
            _ = try await client.securityConfig(level: 0)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? TuyaCloudError)?.code, TuyaCloudError.badResponse().code)
        }
    }

    func testWifiEnabledReadsMetaWifiEnableFromDeviceGet() async throws {
        let transport = replies([
            ["success": true, "result": ["meta": ["wifiEnable": false]]],
            ["success": true, "result": ["meta": ["wifiEnable": true]]]
        ])
        let client = try await signedIn(transport)
        let first = try await client.wifiEnabled(deviceId: "bf01fake")
        let second = try await client.wifiEnabled(deviceId: "bf01fake")
        XCTAssertEqual(first, false)
        XCTAssertEqual(second, true)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(query(request, "a"), "thing.m.device.get")
        XCTAssertEqual(query(request, "v"), "4.1")
        XCTAssertEqual(try postData(request)["devId"].stringValue, "bf01fake")
    }

    func testWifiEnabledIsNilWhenTheKeyIsAbsentOrNotABoolean() async throws {
        let client = try await signedIn(replies([
            ["success": true, "result": ["meta": ["other": 1]]],
            ["success": true, "result": ["meta": ["wifiEnable": "true"]]],
            ["success": true, "result": ["name": "no meta"]]
        ]))
        let absent = try await client.wifiEnabled(deviceId: "bf01fake")
        let text = try await client.wifiEnabled(deviceId: "bf01fake")
        let noMeta = try await client.wifiEnabled(deviceId: "bf01fake")
        XCTAssertNil(absent)
        XCTAssertNil(text)
        XCTAssertNil(noMeta)
    }

    func testRegionIsTheConfiguredRegionUpperCased() async throws {
        var config = Vectors.config
        config.region = "eu"
        let client = try makeClient(transport: replies([]), config: config)
        let region = await client.wifiRegion()
        XCTAssertEqual(region, "EU")
    }
}
