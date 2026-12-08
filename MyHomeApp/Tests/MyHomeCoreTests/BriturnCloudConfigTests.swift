import Foundation
import XCTest
@testable import BriturnCloud
@testable import MyHomeCore

final class BriturnCloudConfigTests: XCTestCase {
    private var dictionary: [String: Any] {
        ["hostTemplate": "app-%s.example.invalid", "keychainService": "test.service", "defaultRegion": "eu",
         "appKey": "K", "appSecure": "S", "appVersion": "1", "appBuild": "2", "osName": "O",
         "osVersion": "3", "platform": "P", "sdkVersion": "4", "apiVersion": "5"]
    }

    func testDecodeAndHostForRegion() throws {
        let config = try BriturnCloudConfig.decode(dictionary: dictionary)
        XCTAssertEqual(config.host(for: .us), "app-us.example.invalid")
        XCTAssertEqual(config.region(forHost: "app-eu.example.invalid"), .eu)
        XCTAssertNil(config.region(forHost: "app-xx.example.invalid"))
        XCTAssertEqual(config.defaultRegion, .eu)
    }

    func testMissingKeyNamesOnlyTheKey() {
        var broken = dictionary
        broken["appSecure"] = nil
        XCTAssertThrowsError(try BriturnCloudConfig.decode(dictionary: broken)) { error in
            XCTAssertEqual((error as? BriturnCloudError)?.errorDescription, "Briturn is not configured (appSecure).")
        }
        var noToken = dictionary
        noToken["hostTemplate"] = "app.example.invalid"
        XCTAssertThrowsError(try BriturnCloudConfig.decode(dictionary: noToken))
    }

    func testUnconfiguredClientIsInert() async throws {
        let client = BriturnCloudClient(config: nil)
        let account = try await client.savedAccount()
        XCTAssertNil(account)
        let devices = try await client.syncDevices()
        XCTAssertTrue(devices.isEmpty)
        do {
            _ = try await client.signIn(email: "a@example.invalid", password: "x", region: .us)
            XCTFail("expected notConfigured")
        } catch BriturnCloudError.notConfigured { }
    }

    func testMacLoaderReadsEnvironmentFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("briturn-\(UUID().uuidString).plist")
        try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let config = BriturnCloudConfig.loadForMac(
            bundle: Bundle(for: BriturnCloudConfigTests.self),
            environment: [BriturnCloudConfig.environmentFileKey: url.path])
        XCTAssertEqual(config?.keychainService, "test.service")
        XCTAssertNil(BriturnCloudConfig.loadForMac(bundle: Bundle(for: BriturnCloudConfigTests.self), environment: [:]))
    }
}
