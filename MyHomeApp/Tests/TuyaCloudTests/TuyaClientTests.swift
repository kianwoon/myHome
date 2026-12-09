import Foundation
import XCTest
@testable import TuyaCloud

/// Behaviour that is Swift-specific: config validation, error hygiene,
/// retry bounds and session persistence.
final class TuyaClientTests: XCTestCase {
    private func replies(_ entries: [TuyaJSON]) -> ScriptedTransport {
        ScriptedTransport(responses: entries.map { ScriptedTransport.data(for: $0) })
    }

    private let sessionError: TuyaJSON = ["success": false, "errorCode": "USER_SESSION_INVALID"]

    // MARK: Config

    func testConfigDecodesFromJSONAndPlist() throws {
        let json = Data(Vectors.document["config"].compactString().utf8)
        let fromJSON = try TuyaCloudConfig.decode(json: json)
        let plist = try PropertyListEncoder().encode(fromJSON)
        XCTAssertEqual(try TuyaCloudConfig.decode(plist: plist), fromJSON)
    }

    func testMissingOrEmptyConfigThrowsNamedError() throws {
        var object = Vectors.document["config"].objectValue ?? TuyaJSONObject()
        object["secret"] = nil
        XCTAssertThrowsError(try TuyaCloudConfig.decode(json: Data(TuyaJSON.object(object).compactString().utf8))) {
            XCTAssertEqual(($0 as? TuyaCloudError)?.code, "CONFIG_INVALID:secret")
        }
        var config = Vectors.config
        config.clientId = "  "
        XCTAssertThrowsError(try config.validate()) {
            XCTAssertEqual(($0 as? TuyaCloudError)?.code, "CONFIG_INVALID:clientId")
        }
        config = Vectors.config
        config.endpointTemplate = "not a url"
        XCTAssertThrowsError(try config.validate())
        XCTAssertThrowsError(try TuyaCloudConfig.decode(json: Data("{}".utf8)))
    }

    func testEmptyEmailThrowsAndConfigDoesNotPrintSecrets() throws {
        XCTAssertThrowsError(try TuyaCloudClient(
            config: Vectors.config, credentials: TuyaCloudCredentials(email: ""))) {
            XCTAssertEqual(($0 as? TuyaCloudError)?.code, "CONFIG_INVALID:email")
        }
        let text = "\(Vectors.config) \(TuyaCloudCredentials(email: "e@x.invalid", password: "pw-leak-check"))"
        XCTAssertFalse(text.contains(Vectors.config.secret))
        XCTAssertFalse(text.contains("pw-leak-check"))
    }

    // MARK: Errors and retry

    func testServerErrorCarriesOnlyTheCode() async throws {
        let transport = replies([["success": false, "errorCode": "SOME_CODE", "result": "sid-must-not-leak"]])
        let client = try makeClient(transport: transport)
        await client.restoreSession(sid: "sid-secret-value")
        do {
            _ = try await client.deviceStatus(deviceId: "d")
            XCTFail("expected a throw")
        } catch let error as TuyaCloudError {
            XCTAssertEqual(error.code, "SOME_CODE")
            XCTAssertEqual(error.number, TuyaErrorNumber.cloud)
            XCTAssertFalse(error.isSession)
            XCTAssertFalse("\(error)".contains("sid-secret-value"))
        }
    }

    func testDeviceSecKeyReadsTheDetailResultAndNilWhenAbsent() async throws {
        let withKey = replies([["success": true, "result": ["secKey": "fake-seckey-0123", "devId": "d"]]])
        let client = try makeClient(transport: withKey)
        await client.restoreSession(sid: "sid-fake")
        let found = try await client.deviceSecKey(deviceId: "d")
        XCTAssertEqual(found, "fake-seckey-0123")
        XCTAssertEqual(withKey.requests.count, 1)

        let without = replies([["success": true, "result": ["devId": "d"]]])
        let other = try makeClient(transport: without)
        await other.restoreSession(sid: "sid-fake")
        let missing = try await other.deviceSecKey(deviceId: "d")
        XCTAssertNil(missing)
    }

    func testSessionErrorRetriesExactlyOnceAfterRelogin() async throws {
        // Expired -> token -> login -> expired again: one login, one retry, then give up.
        let token = Vectors.document["scenarios"].items
            .first { $0["name"].text == "getdevices_retry_with_password" }?["responses"].items ?? []
        let transport = replies([sessionError, token[1], token[2], sessionError])
        let client = try makeClient(password: "pw-fake", transport: transport)
        await client.restoreSession(sid: "old")
        do {
            _ = try await client.deviceStatus(deviceId: "d")
            XCTFail("expected a throw")
        } catch let error as TuyaCloudError {
            XCTAssertTrue(error.isSession)
        }
        XCTAssertEqual(transport.requests.count, 4)
        XCTAssertEqual(transport.remaining, 0)
    }

    func testPasswordlessSessionErrorIsNotRetried() async throws {
        let transport = replies([sessionError])
        let client = try makeClient(transport: transport)
        await client.restoreSession(sid: "old")
        do {
            _ = try await client.deviceStatus(deviceId: "d")
            XCTFail("expected a throw")
        } catch let error as TuyaCloudError {
            XCTAssertEqual(error.code, "USER_SESSION_INVALID")
        }
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testTransportFailureSurfacesClassOnly() async throws {
        struct Failing: TuyaHTTPTransport {
            func send(_ request: URLRequest) async throws -> Data {
                throw TuyaCloudError(code: "TIMEOUT", number: TuyaErrorNumber.timeout)
            }
        }
        let client = try makeClient(transport: Failing())
        await client.restoreSession(sid: "old")
        do {
            _ = try await client.deviceStatus(deviceId: "d")
            XCTFail("expected a throw")
        } catch let error as TuyaCloudError {
            XCTAssertEqual(error.number, TuyaErrorNumber.timeout)
        }
    }

    // MARK: Session persistence

    func testSessionStateRoundTrip() async throws {
        let client = try makeClient(transport: replies([]))
        let initial = await client.sessionState()
        XCTAssertNil(initial)
        let restored = await client.restoreSession(sid: "")
        XCTAssertFalse(restored)
        await client.restoreSession(TuyaSessionState(sid: "sid-1", at: "at-1", savedAt: 1234))
        let state = await client.sessionState()
        XCTAssertEqual(state, TuyaSessionState(sid: "sid-1", at: "at-1", savedAt: 1234))
        let encoded = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(TuyaSessionState.self, from: encoded), state)
        await client.clearSession()
        let cleared = await client.sessionState()
        XCTAssertNil(cleared)
    }
}
