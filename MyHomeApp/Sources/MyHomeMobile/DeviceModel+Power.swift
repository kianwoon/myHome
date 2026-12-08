import Foundation

/// What a tile, a room switch and the "On now" strip need from a device.
/// A device counts as switchable only when its spec has exactly one boolean
/// control; with several, which one means "power" would be a guess, so those
/// devices open `DeviceView` and stay out of on/off counts.
extension DeviceModel {
    var powerControl: BooleanControl? { controls.count == 1 ? controls[0] : nil }

    /// Nil when the device has no single power control or no value was read yet.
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
