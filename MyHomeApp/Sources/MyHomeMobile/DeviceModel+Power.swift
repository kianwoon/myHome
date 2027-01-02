import Foundation
import HomeReach

/// What a tile, a room switch and the "On now" strip need from a device.
/// `powerControl` (set at init from the plist's `home.primaryPowerRule`) is the
/// one boolean that means "power"; a device without one opens `DeviceView` and
/// stays out of on/off counts. Devices with several controls reach their full
/// controls in `DeviceView` through the tile's context menu.
extension DeviceModel {
    /// The power value that may be called live (confirmed by a path that is current now): nil when
    /// there is no power control or the value is unknown or stale ("Was on", R5). The one source for
    /// tiles, counts and the "On now" strip; never read `dpValues` for this.
    var isOn: Bool? {
        guard powerControl != nil, case .live(let on, _) = reach.power else { return nil }
        return on
    }

    /// The brightness bar's send does not make a device busy: a power tap goes in behind it.
    var isBusy: Bool { blocksPower }

    /// Writes the power dp and says how it ended; nil when another write is still in flight.
    @discardableResult
    func setPower(_ value: Bool) async -> TapOutcome? {
        guard let control = powerControl, !blocksPower else { return nil }
        return await set(dpId: control.dpId, value: .bool(value))
    }

    /// The light of a device that is something else first (a ceiling fan): its own switch, apart from
    /// `powerControl`. Nil when it has none.
    private var ownLightDp: String? {
        guard let power = powerControl else { return nil }
        return controls.first { LitTuyaCodes.lightSwitch.contains($0.code) && $0.dpId != power.dpId }?.dpId
    }

    /// Whether that light is on, only while its reading is current.
    var lightIsOn: Bool? { ownLightDp.flatMap { isWriting($0) ? nil : currentBool($0) } }

    /// On when the device or its own light is: what tiles, counts and "On now" show.
    var anyOn: Bool? { lightIsOn == true ? true : isOn }

    /// Whether it has a light of its own with no current reading.
    var ownLightIsUnknown: Bool { ownLightDp != nil && lightIsOn == nil }

    /// Switches off the device's own light, then its power, each unless it is live off: one with no
    /// current reading may well be on. Cancelled in between (the app's background time is over), the power is left.
    func setAllOff() async {
        guard !blocksPower else { return }
        if lightIsOn != false, let ownLightDp { await set(dpId: ownLightDp, value: .bool(false)) }
        if isOn != false, !Task.isCancelled { await setPower(false) }
    }

    /// Flips a live value; with no live value there is nothing to flip (R4: an unconfirmed device
    /// is never toggled blind), so it does nothing and returns nil.
    @discardableResult
    func togglePower() async -> TapOutcome? {
        guard let current = isOn else { return nil }
        return await setPower(!current)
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
