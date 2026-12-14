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

    // MARK: Position (a curtain: open or closed instead of on or off)
    // The position dp codes and the closed threshold come from the plist (`HomeLayout.positionCodes`,
    // `closedAtPercent`); nothing is named here.

    /// Position as a percent of the dp's own range (0...100): the first configured code the spec has
    /// as a number with a usable range and a reading; nil for a device without one.
    func positionPercent(codes: [String]) -> Double? {
        for code in codes {
            guard let datapoint = datapoints.first(where: { $0.code == code }),
                  case .number(let range) = datapoint.kind, range.max > range.min,
                  let raw = dpValues[datapoint.dpId]?.numberValue else { continue }
            let fraction = (raw - Double(range.min)) / Double(range.max - range.min)
            return min(max(fraction, 0), 1) * 100
        }
        return nil
    }

    /// Whether the spec has a position dp among `codes`.
    func hasPosition(codes: [String]) -> Bool {
        datapoints.contains { datapoint in
            if case .number = datapoint.kind { return codes.contains(datapoint.code) }
            return false
        }
    }

    /// The one source of truth for how open the device is (0...100): the position itself, or 100 minus
    /// it when the motor counts closed (`inverted`); nil when unknown.
    func openPercent(codes: [String], inverted: Bool) -> Double? {
        positionPercent(codes: codes).map { inverted ? 100 - $0 : $0 }
    }

    /// True when the open percent is above `closedAt`, false at or below it; nil when unknown.
    func isOpen(codes: [String], closedAt: Double, inverted: Bool) -> Bool? {
        openPercent(codes: codes, inverted: inverted).map { $0 > closedAt }
    }
}
