import Foundation
import NativeBackend

extension DeviceStore {
    /// A plain Tuya device: not a Briturn light, speaker or Bluetooth-only entry.
    public func isPlainTuya(_ device: Device) -> Bool {
        !isBriturn(device) && !isKEF(device) && !isCast(device) && !device.isBLE
    }

    /// Whether a command can reach a Tuya device now (same rule as the iPhone app): reachable on
    /// the LAN, OR the cloud does not say offline, OR heard nearby over Tuya Bluetooth. An unknown
    /// cloud state.
    public func isTuyaReachable(_ device: Device) -> Bool {
        tuyaReachability(device) != .offline
    }

    /// The path a Tuya command takes now: LAN, then Bluetooth, then the cloud; `.offline` when
    /// none applies.
    func tuyaReachability(_ device: Device) -> Reachability {
        // `device.online` only says the roster has an IP; the LAN counts as live only when the
        // last status read came over it (not through the cloud).
        Self.tuyaPath(lan: device.hasAddress && statusViaCloud[device.id] == false, cloudOnline: cloudOnline[device.id],
                      nearby: tuyaNearby.contains(device.id), hasAddress: device.hasAddress)
    }

    /// The reachability rule alone, so it is testable without a store. A cloud state not fetched
    /// yet counts as reachable only for a device with an address (its card does not flash
    /// disabled at launch); with no address and no cloud word there is no control path.
    nonisolated static func tuyaPath(lan: Bool, cloudOnline: Bool?, nearby: Bool, hasAddress: Bool) -> Reachability {
        if lan { return .wifi }
        if nearby { return .bluetooth }
        if cloudOnline == true || (cloudOnline == nil && hasAddress) { return .cloud }
        return .offline
    }

    /// Re-reads which Tuya devices are in Bluetooth range; publishes only on a change. A failed
    /// call keeps the last set.
    func refreshTuyaNearby() async {
        guard let reply = try? await bridge.request(["cmd": NativeBridge.nearbyCommand], timeout: Self.statusRequestTimeout),
              reply["ok"] as? Bool == true, let raw = reply[NativeBridge.nearbyReplyKey] as? [Any] else { return }
        let current = Set(raw.compactMap { $0 as? String })
        if current != tuyaNearby { tuyaNearby = current }
        applyHeardTimes(reply[NativeBridge.nearbyHeardKey])
        if let capable = reply[NativeBridge.bluetoothCapableKey] as? [Any] {
            tuyaReach.live.capable = Set(capable.compactMap { $0 as? String })
        }
    }

    /// Test seam: replaces the nearby set.
    func setTuyaNearbyForTest(_ ids: Set<String>) { tuyaNearby = ids }
}
