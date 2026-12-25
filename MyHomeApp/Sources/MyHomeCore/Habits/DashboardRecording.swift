// baseline-guard:allow new source file, no prior baseline
// Habit recording for dashboard gestures that write through DeviceStore
// directly (power toggles, brightness and fan-speed controls, cover buttons).
// Those never reach `DeviceController.perform`, so they are recorded here as
// the same semantic commands the controller would log, with origin .dashboard.
// The UI calls these AFTER a successful write, and only at the gestures that
// bypass the controller: controller-driven writes (voice, KEF / Cast cards,
// scenes) are recorded by `perform` itself and must never be recorded twice.
// Schedules, retries and scene runs never come through here.
import Foundation

public extension DeviceController {
    /// One command sent to a single device from a dashboard control.
    func recordDashboard(_ command: DeviceCommand, device: Device) {
        habitRecorder?.record(deviceId: device.id, command: command, origin: .dashboard)
    }

    /// One command written to a whole Briturn group at once; keyed like a scene group step.
    func recordDashboard(_ command: DeviceCommand, group: String) {
        habitRecorder?.record(deviceId: SceneStep.groupTarget(group), command: command, origin: .dashboard)
    }

    /// A generic spec-driven dp write: only the dps that mean a semantic
    /// command (power, work mode) are recorded; anything else is not a habit.
    func recordDashboardDps(_ device: Device, dpId: String, code: String?, value: DPSValue) {
        if dpId == CapabilityMap.powerDp(profile(for: device)), let on = value.boolValue {
            recordDashboard(.power(on), device: device)
        } else if let code, CapabilityMap.Tuya.modeCodes.contains(code.lowercased()), let mode = value.stringValue {
            recordDashboard(.mode(mode), device: device)
        }
    }

    /// A raw Tuya brightness write, recorded as the percent the level command uses.
    func recordDashboardLevel(_ device: Device, dpId: String, raw: Double) {
        guard let target = CapabilityMap.levelTarget(profile(for: device)), target.dpId == dpId else { return }
        recordDashboard(.level(Percent.unscaled(raw, from: target.range.lowerBound, target.range.upperBound)), device: device)
    }
}
