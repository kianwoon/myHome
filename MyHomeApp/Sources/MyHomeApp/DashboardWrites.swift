// baseline-guard:allow new source file, no prior baseline
// The dashboard controls' write calls, with habit recording attached. Each one
// performs the same DeviceStore write the control always did and, only when
// the write went through, records the household's gesture (origin .dashboard)
// so habit learning sees hand-made changes too. Controller-driven writes
// (voice, KEF / Cast cards, scenes) never use these: `perform` records them.
import MyHomeCore

@MainActor
extension DeviceStore {
    private var habits: DeviceController { AppServices.shared.controller }

    /// Power for one device (`toggle` routes Briturn lights itself). Off takes a fan's light with it,
    /// except with `powerOnly` (the panel's own fan switch).
    func dashboardPower(_ device: Device, to on: Bool, powerOnly: Bool = false) async {
        // Only its light was on: that is no "fan off" habit.
        if !on, !powerOnly, onlyLightOnText(device) != nil {
            _ = await turnAllOff(device)
            return
        }
        if await on || powerOnly ? toggle(device, to: on) : turnAllOff(device) { habits.recordDashboard(.power(on), device: device) }
    }

    /// Power for a whole Briturn group.
    func dashboardGroupPower(_ group: String, to on: Bool) async {
        let acks = await setBriturnGroupState(group, on: on)
        if acks.values.contains(where: { if case .failed = $0 { return false } else { return true } }) {
            habits.recordDashboard(.power(on), group: group)
        }
    }

    /// Brightness percent for one Briturn light.
    func dashboardBrightness(_ device: Device, _ percent: Int) async {
        if case .failed = await setBriturn(device, brightness: percent) { return }
        habits.recordDashboard(.level(percent), device: device)
    }

    /// Brightness percent for a whole Briturn group: only its lit members while any is on.
    func dashboardGroupBrightness(_ group: String, _ percent: Int) async {
        if await setGroupBrightness(group, percent) { habits.recordDashboard(.level(percent), group: group) }
    }

    /// A dp write that stands for one semantic command (fan speed, cover button).
    func dashboardSetDps(_ device: Device, _ values: [String: Any], optimistic: [String: DPSValue] = [:], as command: DeviceCommand) async {
        if await setDps(device, values, optimistic: optimistic) { habits.recordDashboard(command, device: device) }
    }

    /// A curtain open / stop / close button.
    func dashboardCoverButton(_ device: Device, key: String, value: String) async {
        if let cover = CoverAction(rawValue: value) {
            await dashboardSetDps(device, [key: value], optimistic: [key: .string(value)], as: .cover(cover))
        } else {
            await setDps(device, [key: value], optimistic: [key: .string(value)])
        }
    }

    /// A generic spec-driven dp write; only power / work-mode dps are recorded.
    func dashboardSetSpecDps(_ device: Device, dpId: String, code: String, value: DPSValue, raw: Any) async {
        if await setDps(device, [dpId: raw], optimistic: [dpId: value]) {
            habits.recordDashboardDps(device, dpId: dpId, code: code, value: value)
        }
    }

    /// A raw Tuya brightness or curtain-position write (recorded as a level percent).
    func dashboardTuyaLevel(_ device: Device, dpId: String, raw: Int) async {
        if await setDps(device, [dpId: raw]) { habits.recordDashboardLevel(device, dpId: dpId, raw: Double(raw)) }
    }
}
