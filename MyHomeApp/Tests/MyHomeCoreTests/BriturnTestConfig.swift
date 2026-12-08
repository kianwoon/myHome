import Foundation
@testable import BriturnCloud

extension BriturnCloudConfig {
    /// Fake-credential fixture mirroring the Info.plist shape.
    static let fixture = BriturnCloudConfig(
        hostTemplate: "app-%s.briturn.net", keychainService: "test.briturn-cloud", defaultRegion: .us,
        appKey: "BR001", appSecure: "TEST_ONLY", appVersion: "1.0.23", appBuild: "67",
        osName: "Android", osVersion: "36", platform: "MyHome-macOS", sdkVersion: "1.0", apiVersion: "1")
}

extension BriturnCloudClient {
    convenience init(transport: any BriturnHTTPTransport, storage: any BriturnSessionStorage,
                     now: @escaping () -> Date = Date.init) {
        self.init(transport: transport, storage: storage, config: .fixture, now: now)
    }
}
