import Foundation
import XCTest
@testable import NativeBackend

/// setconfig: new IoT Core credentials are tested against the (scripted) cloud
/// before anything is written (bridge.py handle_setconfig :2785).
final class BridgeIoTSetConfigTests: XCTestCase {
    private let acceptedRoster = IoTReply.ok(#"{"devices": [], "has_more": false}"#)
    private let submit: [String: Any] = ["cmd": "setconfig", "apiKey": "newkey", "apiSecret": "newsecret", "apiRegion": "us"]

    private func rig(existing: [String: Any]? = nil) throws -> BridgeRig {
        let rig = try BridgeRig(self)
        if let existing = existing { try rig.writeCredentials(existing) }
        return rig
    }

    private func stored(_ rig: BridgeRig) throws -> [String: Any]? {
        try JSONSerialization.jsonObject(with: Data(contentsOf: rig.credentialsURL)) as? [String: Any]
    }

    func testAcceptedCredentialsAreTestedThenWrittenOwnerOnlyKeepingOtherFields() async throws {
        let rig = try rig(existing: ["apiKey": "old", "apiSecret": "old", "apiRegion": "eu", "appApiPassword": "keep-me"])
        rig.iot.route("GET", "associated-users/devices", acceptedRoster)
        let reply = try await rig.send(submit)
        assertKeys(reply, ["ok", "tested", "source"])
        XCTAssertEqual(reply["tested"] as? Bool, true)
        XCTAssertEqual(reply["source"] as? String, "cloud")
        let saved = try stored(rig)
        XCTAssertEqual(saved?["apiKey"] as? String, "newkey")
        XCTAssertEqual(saved?["apiRegion"] as? String, "us")
        XCTAssertEqual(saved?["appApiPassword"] as? String, "keep-me")
        let mode = try FileManager.default.attributesOfItem(atPath: rig.credentialsURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        let host = try XCTUnwrap(rig.iot.calls.first?.url)
        XCTAssertTrue(host.contains("openapi.tuyaus.com"), "the submitted region's host: \(host)")
    }

    func testARefusedKeyIsAuthFailedAndNothingIsWritten() async throws {
        let rig = try rig(existing: ["apiKey": "old", "apiSecret": "old", "apiRegion": "eu"])
        let before = try Data(contentsOf: rig.credentialsURL)
        rig.iot.tokenText = #"{"success": false, "msg": "clientId is invalid", "code": 1004}"#
        let reply = try await rig.send(submit)
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["error"] as? String, "auth failed")
        XCTAssertEqual(try Data(contentsOf: rig.credentialsURL), before, "the stored file is untouched")
    }

    func testARejectedRosterCallIsATestFailureAndNothingIsWritten() async throws {
        let rig = try rig()
        rig.iot.route("GET", "associated-users/devices", IoTReply.failure)
        let reply = try await rig.send(submit)
        XCTAssertEqual(reply["error"] as? String, "cloud test failed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.credentialsURL.path), "nothing was created")
    }

    func testANetworkFailureNamesTheExceptionAndWritesNothing() async throws {
        let rig = try rig()
        rig.iot.failWith = URLError(.notConnectedToInternet)
        let reply = try await rig.send(submit)
        XCTAssertTrue((reply["error"] as? String ?? "").hasPrefix("cloud test failed: "), "\(reply)")
        XCTAssertFalse((reply["error"] as? String ?? "").contains("http"), "no URL in the reply")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.credentialsURL.path))
    }

    func testMissingFieldsAreRefusedBeforeAnyRequest() async throws {
        let rig = try rig()
        let noSecret = try await rig.send(["cmd": "setconfig", "apiKey": "k", "apiRegion": "us"])
        XCTAssertEqual(noSecret["error"] as? String, "apiKey and apiSecret required")
        let noRegion = try await rig.send(["cmd": "setconfig", "apiKey": "k", "apiSecret": "s"])
        XCTAssertEqual(noRegion["error"] as? String, "apiRegion required")
        let blank = try await rig.send(["cmd": "setconfig", "apiKey": "  "])
        XCTAssertEqual(blank["error"] as? String, "apiKey required")
        let wrongType = try await rig.send(["cmd": "setconfig", "apiKey": 5])
        XCTAssertEqual(wrongType["error"] as? String, "apiKey must be a string")
        XCTAssertTrue(rig.iot.calls.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.credentialsURL.path))
    }

    func testAnEmptySecretKeepsTheStoredOneForTheTest() async throws {
        let rig = try rig(existing: ["apiKey": "old", "apiSecret": "stored-secret", "apiRegion": "eu"])
        rig.iot.route("GET", "associated-users/devices", acceptedRoster)
        let reply = try await rig.send(["cmd": "setconfig", "apiKey": "newkey", "apiSecret": ""])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        let saved = try stored(rig)
        XCTAssertEqual(saved?["apiSecret"] as? String, "stored-secret")
        XCTAssertEqual(saved?["apiKey"] as? String, "newkey")
    }

    func testConfigReadsBackMaskedAfterASuccessfulSave() async throws {
        let rig = try rig()
        rig.iot.route("GET", "associated-users/devices", acceptedRoster)
        _ = try await rig.send(submit)
        let reply = try await rig.send(["cmd": "config"])
        let config = try XCTUnwrap(reply["config"] as? [String: Any])
        assertKeys(config, ["apiKey", "apiSecretMasked", "apiRegion", "appApiEmail", "appApiCountryCode", "appApiSignedIn",
                            "appApiEmailMasked", "devicesPath", "pollNotes"])
        XCTAssertEqual(config["apiSecretMasked"] as? String, "news\u{2026}ret")
        XCTAssertFalse(String(describing: config).contains("newsecret"))
    }
}
