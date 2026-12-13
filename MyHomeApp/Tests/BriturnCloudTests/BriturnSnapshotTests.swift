import XCTest
@testable import BriturnCloud

final class BriturnSnapshotTests: XCTestCase {
    private func device(id: Int, mac: String, group: String? = nil) throws -> BriturnCloudDevice {
        var device = try BriturnCloudDevice(json: [
            "deviceId": id, "entityType": "TCP_WF", "productId": 95, "macAddress": mac, "name": "Lamp \(id)",
            "entityData": ["online": true], "functionList": [["function": "POWER"]]], homeID: 7)
        device.groupName = group
        return device
    }

    private let state = BriturnState(on: true, rawPower: 35, mode: 1, r: 1, g: 2, b: 3, w: 4, cool: 5, firmware: 12)

    func testRoundTripKeepsDevicesAndReadings() throws {
        let lamp = try device(id: 1, mac: "aabbccddeeff", group: "Hall")
        let snapshot = BriturnSnapshot(savedAt: Date(timeIntervalSince1970: 1000), devices: [lamp],
                                       readings: [lamp.canonicalID: state])
        let decoded = try XCTUnwrap(BriturnSnapshot.decode(snapshot.encoded()))
        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.lights.first?.device.groupName, "Hall")
        XCTAssertEqual(decoded.lights.first?.reading?.state, state)
    }

    func testReadingsOfRemovedLightsAreDropped() throws {
        let lamp = try device(id: 1, mac: "aabbccddeeff")
        let snapshot = BriturnSnapshot(savedAt: Date(), devices: [lamp],
                                       readings: [lamp.canonicalID: state, "briturn-gone": state])
        XCTAssertEqual(snapshot.lights.count, 1)
    }

    func testLightWithoutReadingHasNone() throws {
        let lamp = try device(id: 2, mac: "")
        let snapshot = BriturnSnapshot(savedAt: Date(), devices: [lamp], readings: [:])
        XCTAssertNil(snapshot.lights.first?.reading)
    }

    func testCorruptDataIsNotUsed() {
        XCTAssertNil(BriturnSnapshot.decode(Data("not json".utf8)))
    }

    func testEncodedFormCarriesNoCredentialFields() throws {
        let lamp = try device(id: 1, mac: "aabbccddeeff")
        let text = String(decoding: try BriturnSnapshot(savedAt: Date(), devices: [lamp], readings: [:]).encoded(), as: UTF8.self)
        for word in ["token", "password", "secret", "key"] { XCTAssertFalse(text.lowercased().contains(word), word) }
    }
}
