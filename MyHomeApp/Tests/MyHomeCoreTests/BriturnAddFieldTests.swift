import XCTest
@testable import BriturnBLE
@testable import BriturnCloud

/// The add-body fields as verified live on 2026-12-14: the light's cmd 7 `lver` carries the cloud's
/// productId (hex prefix) and is stored as `firmwareVer`; `version` comes from a light of the same
/// product already in the home. Values here are shaped like that light, ids are fake.
final class BriturnAddFieldTests: XCTestCase {
    private func netState(_ json: String) -> BriturnNetState? {
        BriturnReplyParser.netState(Array(json.utf8))
    }

    func testProductIdIsTheHexPrefixOfLver() {
        let state = netState(#"{"code":0,"payload":{"MAC":"0123456789AB","MID":"M-1","lver":"5F_293_20250821_ZG-X"}}"#)
        XCTAssertEqual(state?.lverProductID, 95)
    }

    func testNoLverMeansNoProductIdFromTheLight() {
        XCTAssertNil(netState(#"{"code":0,"payload":{"MAC":"0123456789AB"}}"#)?.lverProductID)
    }

    func testLverGoesToTheCloudAsFirmwareVerAndADashIconFlagIsDropped() {
        let fields = netState(#"{"code":0,"payload":{"MID":"M-1","lver":"5F_293_20250821_ZG-X","iconFlage":"-","aesVer":1}}"#)?.cloudFields() ?? [:]
        XCTAssertEqual(fields["firmwareVer"] as? String, "5F_293_20250821_ZG-X")
        XCTAssertEqual(fields["moduleId"] as? String, "M-1")
        XCTAssertNil(fields["version"])
        XCTAssertNil(fields["iconFlag"])
        XCTAssertEqual(fields["aesVer"] as? Int, 1)
    }

    func testServerTextInBothShapes() {
        XCTAssertEqual(BriturnAddFlow.parseServer("TCP,8816,host.example.net")?.ip, "host.example.net")
        XCTAssertEqual(BriturnAddFlow.parseServer("TCP,8816,host.example.net")?.port, 8816)
        XCTAssertEqual(BriturnAddFlow.parseServer("10.0.0.5,8816")?.ip, "10.0.0.5")
        XCTAssertNil(BriturnAddFlow.parseServer("TCP"))
    }

    func testMacIdGoesToTheCloudAsSecurityId() {
        let fields = netState(#"{"code":0,"payload":{"MID":"M-1","MACID":"FAKE-SEC-ID"}}"#)?.cloudFields() ?? [:]
        XCTAssertEqual(fields["securityId"] as? String, "FAKE-SEC-ID")
    }

    func testReferenceVersionComesFromAMatchingLightInTheHome() {
        let items: [[String: Any]] = [
            ["productId": 12, "version": 3, "entityData": ["property": ["moduleID": "M-1"]]],
            ["productId": 95, "version": 4, "entityData": ["property": ["moduleID": "OTHER"]]],
            ["productId": 95, "version": 10, "entityData": ["property": ["moduleID": "M-1"]]],
        ]
        XCTAssertEqual(BriturnCloudClient.referenceVersion(in: items, productID: 95, moduleID: "M-1"), 10)
        XCTAssertNil(BriturnCloudClient.referenceVersion(in: items, productID: 7, moduleID: nil))
    }
}
