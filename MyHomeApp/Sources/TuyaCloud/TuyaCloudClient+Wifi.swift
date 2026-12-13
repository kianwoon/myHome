import Foundation

// The cloud half of "Connect to Wi-Fi" for an already-bound Bluetooth device
// (docs/tuya-ble-activation.md section 11). Calls and result shapes are from the app SDK and
// read-only probes; `secket` and the security config are secrets the caller must never log.

extension TuyaCloudClient {
    /// `secket` from `thing.m.env.get`: the "env" value of the Wi-Fi info the device is sent.
    public func wifiEnvSecket() async throws -> String {
        let result = try await deviceCall(TuyaCall("thing.m.env.get", version: Self.wifiEnvVersion))
        guard let secket = result.objectValue?["secket"]?.stringValue else { throw TuyaCloudError.badResponse() }
        return secket
    }

    /// The security config object (`thing.m.device.security.config`) a PSK device needs as "reg".
    /// `level` is the securityLevel the device reported. The SDK reads the result as a string, so a
    /// string that parses to a JSON object is accepted too.
    public func securityConfig(level: Int) async throws -> TuyaJSON {
        let result = try await deviceCall(TuyaCall(
            "thing.m.device.security.config", version: Self.securityConfigVersion,
            payload: ["securityLevel": .int(level)]))
        if result.objectValue != nil { return result }
        if let text = result.stringValue, let parsed = try? TuyaJSON.parse(Data(text.utf8)), parsed.objectValue != nil {
            return parsed
        }
        throw TuyaCloudError.badResponse()
    }

    /// `meta.wifiEnable` of the device detail: true once the device is on Wi-Fi and in the cloud.
    /// nil when the record carries no such boolean (the caller treats that as unknown).
    public func wifiEnabled(deviceId: String) async throws -> Bool? {
        let result = try await deviceCall(TuyaCall(
            "thing.m.device.get", version: Self.deviceDetailVersion,
            payload: ["devId": .string(deviceId)]))
        return result.objectValue?["meta"]?.objectValue?["wifiEnable"]?.boolValue
    }

    /// The region value the device is sent as "region". The app derives it from its own data
    /// centre; the exact format is not confirmed, so this is inferred from the configured region
    /// token (upper case, e.g. "EU"). The one place that choice lives.
    public func wifiRegion() -> String { config.region.uppercased() }

    // Per-action protocol versions the app sends (not configurable).
    static let wifiEnvVersion = "1.0"
    static let securityConfigVersion = "1.0"
}
