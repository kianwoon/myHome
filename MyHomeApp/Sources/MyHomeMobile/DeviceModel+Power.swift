import Foundation

/// What a tile, a room switch and the "On now" strip need from a device.
/// `powerControl` (set at init from the plist's `home.primaryPowerRule`) is the
/// one boolean that means "power"; a device without one opens `DeviceView` and
/// stays out of on/off counts. Devices with several controls reach their full
/// controls in `DeviceView` through the tile's context menu.
extension DeviceModel {
    /// Nil when the device has no power control or no value was read yet.
    var isOn: Bool? { powerControl.flatMap { values[$0.dpId] } }

    var isBusy: Bool { busyDp != nil }

    func setPower(_ value: Bool) async {
        guard let control = powerControl, busyDp == nil else { return }
        await set(control, to: value)
    }

    func togglePower() async {
        guard let current = isOn else { return }
        await setPower(!current)
    }
}
