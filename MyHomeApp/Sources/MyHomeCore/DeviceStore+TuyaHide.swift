// Hide from Home (design R-S5): a device that has gone quiet can be taken off the Home pages. It stays
// in Settings and returns by itself when the cloud gets a report from it newer than the hide.
import Foundation

extension DeviceStore {
    /// UserDefaults key of the hidden devices: `{device id: seconds since 1970 when hidden}`.
    nonisolated static let tuyaHiddenStorageKey = "tuya.hiddenFromHome"

    /// Hides a device from the Home window (Settings still lists it). Persisted.
    public func hideFromHome(_ device: Device) {
        tuyaReach.hidden[device.id] = tuyaReach.now()
        persistHidden()
    }

    /// Shows a hidden device on Home again.
    public func showInHome(_ device: Device) {
        guard tuyaReach.hidden.removeValue(forKey: device.id) != nil else { return }
        persistHidden()
    }

    /// True while the device is hidden: it was hidden and the cloud has had no report from it since.
    public func isHiddenFromHome(_ device: Device) -> Bool {
        guard let hiddenAt = tuyaReach.hidden[device.id] else { return false }
        if let reported = tuyaReach.records[device.id]?.cloudLastReport, reported > hiddenAt { return false }
        return true
    }

    /// The devices the Home pages list: every device but those hidden from Home.
    public var homeDevices: [Device] { devices.filter { !isHiddenFromHome($0) } }

    /// Forgets hides the device has outlived (a newer cloud report), so the stored list stays short.
    func releaseReportedHidden() {
        let returned = tuyaReach.hidden.keys.filter { id in
            guard let hiddenAt = tuyaReach.hidden[id], let reported = tuyaReach.records[id]?.cloudLastReport else { return false }
            return reported > hiddenAt
        }
        guard !returned.isEmpty else { return }
        for id in returned { tuyaReach.hidden[id] = nil }
        persistHidden()
    }

    private func persistHidden() {
        tuyaReach.defaults?.set(tuyaReach.hidden.mapValues { $0.timeIntervalSince1970 }, forKey: Self.tuyaHiddenStorageKey)
    }
}
