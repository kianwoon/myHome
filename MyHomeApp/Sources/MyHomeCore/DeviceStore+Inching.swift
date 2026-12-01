// baseline-guard:allow new small extension, no prior baseline
import Foundation

extension DeviceStore {
    /// Minimum gap between cloud dp-log lookups for one device.
    static let powerOnLookupInterval: TimeInterval = 300
    private static let powerOnLookupTimeout: TimeInterval = 20

    /// Fallback for a turn-on MyHome did not observe: while the plug is on
    /// with auto-off enabled and no turn-on time is known, ask the cloud dp
    /// log for the newest dp 1 event and, if it is "on", seed the tracker with
    /// its time. Misses, "off"/empty answers and errors are ignored silently.
    public func refreshPowerOnTime(_ device: Device) async {
        guard dpsById[device.id]?["1"]?.boolValue == true,
              powerOnTracker.poweredOnAt[device.id] == nil,
              let inching = capabilities(for: device).first(where: { $0.isInching }),
              let raw = dpsById[device.id]?[inching.dpId]?.stringValue,
              InchingSetting(base64: raw)?.enabled == true,
              powerOnTracker.claimLookup(device.id, minInterval: Self.powerOnLookupInterval)
        else { return }
        guard let reply = try? await bridge.request(
                ["cmd": "dplast", "id": device.id, "dp": "1"], timeout: Self.powerOnLookupTimeout),
              reply["ok"] as? Bool == true,
              reply["value"] as? Bool == true,
              let at = (reply["at"] as? NSNumber)?.doubleValue
        else { return }
        powerOnTracker.seed(device.id, at: Date(timeIntervalSince1970: at))
    }
}
