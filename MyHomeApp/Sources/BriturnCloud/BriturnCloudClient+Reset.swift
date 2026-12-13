// "Remove & reset" of one light: Briturn's own "Reset Device" call. The cloud drops the light from the
// home; Briturn's app then also sends the light a reset command, which this client does not (its bytes
// are not known). A rejected call throws (`BriturnCloudError.server`); nothing here retries.

import Foundation

public enum BriturnResetEndpoint {
    public static let reset = "/app/device/reset"
}

public enum BriturnResetBody {
    /// Same body for Wi-Fi and Bluetooth lights; ids are JSON numbers.
    public static func reset(deviceID: Int, homeID: Int) -> [String: Any] {
        ["deviceId": deviceID, "homeId": homeID]
    }
}

extension BriturnCloudClient {
    /// Removes the light from the home in the cloud. One call under the session lock.
    public func resetDevice(_ device: BriturnCloudDevice) async throws {
        await acquireSessionOperation()
        defer { releaseSessionOperation() }
        _ = try await authenticatedPost(path: BriturnResetEndpoint.reset,
                                        body: BriturnResetBody.reset(deviceID: device.deviceID, homeID: device.homeID))
    }
}
