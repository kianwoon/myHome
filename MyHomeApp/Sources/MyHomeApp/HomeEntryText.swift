// What a device or light group says and looks like at a glance: its state (lit, on, off, not
// responding), its one-line subtitle, and a light's level. Rows and tiles both read these, so the
// two views of a device never disagree.
import SwiftUI
import MyHomeCore
import BriturnCloud

extension HomeEntry {
    var isLightGroup: Bool { if case .lightGroup = self { return true } else { return false } }
    var device: Device? { if case .device(let device) = self { return device } else { return nil } }
    var isBriturn: Bool { members.allSatisfy { $0.category.lowercased() == DeviceGroup.briturnCategory } }
    var isLight: Bool { isLightGroup || device?.kind == .light }

    /// The device-type group the entry belongs to (light groups are lights), as the sidebar lists them.
    var group: DeviceGroup? {
        if isLightGroup { return .lights }
        guard let device else { return nil }
        return DeviceGroup.allCases.first { $0 != .briturn && $0.contains(device) }
    }
}

extension DeviceStore {
    func rowState(for entry: HomeEntry) -> HomeRowState {
        if isUnavailable(entry) { return .unavailable }
        if let device = entry.device, device.kind == .curtain {
            return isOpen(device) == true ? .on : .off
        }
        guard isOn(entry) else { return .off }
        guard entry.isLight else { return .on }
        let rgb = entry.isLightGroup ? GlowLook.rgb(members: entry.members, in: self)
                                     : entry.device.flatMap { GlowLook.rgb(briturnStatus[$0.id]) }
        return rgb.map { .lit(GlowLook.color($0)) } ?? .on
    }

    func subtitle(for entry: HomeEntry) -> String {
        if isUnavailable(entry) { return MacTheme.phrases?.deviceOfflineText ?? "Not responding" }
        if case .lightGroup(_, let members) = entry,
           let problem = MacTheme.phrases?.groupOfflineText(offline: members.filter { isUnavailable($0) }.count, of: members.count) {
            return problem
        }
        var power = isOn(entry) ? "On" : "Off"
        if case .lightGroup(_, let members) = entry {
            let count = "\(members.count) light\(members.count == 1 ? "" : "s")"
            return [power, whiteOrColour(members), count].compactMap { $0 }.joined(separator: " · ")
        }
        guard let device = entry.device else { return power }
        // A plain Tuya device says what the reach model may claim: its words (Checking…, No response,
        // Quiet · 25 Feb), or its power as confirmed ("Was on · 3 days ago", "Unknown" when not).
        if isPlainTuya(device) {
            switch tuyaTileStatus(device) {
            case .words(let text): return text
            case .power(let text, let live):
                if tuyaHasPower(device) {
                    if let light = onlyLightOnText(device) { return light }
                    if !live { return text }
                    power = text
                }
            }
        }
        let state = state(for: device)
        if isKEF(device) {
            let standby = kefPower(for: device) == true ? "Active" : "Standby"
            let volume = kefState(for: device)?.volume.map { "volume \($0)" }
            return [standby, volume].compactMap { $0 }.joined(separator: " · ")
        }
        if isCast(device) {
            return castState(for: device)?.volume.map { "Volume \($0)%" } ?? device.kind.label
        }
        switch device.kind {
        case .light:
            return [power, whiteOrColour([device])].compactMap { $0 }.joined(separator: " · ")
        case .plug:
            return [power, state.watts.map { "\(DPSValue.format($0)) W" }].compactMap { $0 }.joined(separator: " · ")
        case .fan:
            let speed = state.fanSpeedKey == nil ? nil : "speed \(state.fanSpeed)"
            return [power, speed, fanMode(state), ownLightIsOn(device) ? "light on" : nil].compactMap { $0 }.joined(separator: " · ")
        case .curtain:
            return positionText(device) ?? state.curtainAction?.capitalized ?? device.kind.label
        case .climate, .purifier:
            let parts = [state.temperature.map { "\(DPSValue.format($0)) °C" },
                         state.humidity.map { "\(Int($0.rounded()))%" }]
            let readings = parts.compactMap { $0 }
            return readings.isEmpty ? power : readings.joined(separator: " · ")
        default:
            return power
        }
    }

    /// "colour", "warm white" or "cool white" from the first lit member's real channels.
    private func whiteOrColour(_ members: [Device]) -> String? {
        guard let status = members.compactMap({ briturnStatus[$0.id] }).first(where: { $0.on }) else { return nil }
        if status.hasColour { return "colour" }
        if status.w > status.cool { return "warm white" }
        return status.cool > status.w ? "cool white" : "white"
    }

    /// The fan's first writable choice setting that is not its speed (a mode such as "nature"), from its spec.
    private func fanMode(_ state: DeviceState) -> String? {
        state.capabilities.lazy
            .filter { $0.kind == .enumeration && $0.isWritable && $0.dpId != state.fanSpeedKey }
            .compactMap { state.value($0.dpId)?.stringValue }.first?.capitalized
    }

    // MARK: Light level

    /// Whether the entry has a brightness to show: Briturn lights always, Tuya lights with a brightness dp.
    func hasBrightness(_ entry: HomeEntry) -> Bool {
        entry.isBriturn || entry.device.map { state(for: $0).brightness != nil } == true
    }

    /// Briturn: percent (off lights show their last on level); Tuya: the raw dp value.
    func brightnessLevel(for entry: HomeEntry) -> Double? {
        guard entry.isBriturn else { return entry.device.flatMap { state(for: $0).brightness } }
        let members = entry.members
        let lit = members.filter { briturnStatus[$0.id]?.on == true }
        let levels = (lit.isEmpty ? members : lit).compactMap { briturnDisplayBrightness($0.id) }
        return levels.isEmpty ? nil : levels.reduce(0, +) / Double(levels.count)
    }

    func commitBrightness(_ entry: HomeEntry, _ value: Double) {
        Task {
            switch entry {
            case .lightGroup(let name, _): await dashboardGroupBrightness(name, Int(value.rounded()))
            case .device(let device):
                if entry.isBriturn {
                    await dashboardBrightness(device, Int(value.rounded()))
                } else {
                    await dashboardTuyaLevel(device, dpId: CapabilityMap.Tuya.brightnessFallbackDp, raw: Int(value.rounded()))
                }
            }
        }
    }

    /// Switches the entry (a light group, or one device) on or off.
    func setPower(_ entry: HomeEntry, _ on: Bool) {
        Task {
            switch entry {
            case .lightGroup(let name, _): await dashboardGroupPower(name, to: on)
            case .device(let device): await dashboardPower(device, to: on)
            }
        }
    }
}
