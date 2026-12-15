// One device row of the native window, made to sit in a HomeGroupBox: HomeRowLabel on the left, the
// device's control on the right. A light group is a collapsed DisclosureGroup
// whose members are indented sub-rows. All writes go through the DeviceStore
// calls the old cards use (DashboardWrites.swift); system colours only.
import SwiftUI
import MyHomeCore
import BriturnCloud

struct HomeRowView: View {
    @EnvironmentObject private var store: DeviceStore
    let entry: HomeEntry

    /// Raw range of a Tuya light's brightness dp (same clamp as `DeviceState.brightness`).

    private var title: String { store.title(for: entry) }
    private var unavailable: Bool { store.isUnavailable(entry) }
    private var isGroup: Bool { if case .lightGroup = entry { return true } else { return false } }
    private var device: Device? { if case .device(let device) = entry { return device } else { return nil } }
    private var isBriturn: Bool { entry.members.allSatisfy { $0.category.lowercased() == DeviceGroup.briturnCategory } }
    private var isLight: Bool { isGroup || device?.kind == .light }

    /// Group rows expand only from their chevron, so a click on the rest of the row selects it.
    @State private var expanded = false

    var body: some View {
        if case .lightGroup(let name, let members) = entry {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(expanded ? "Hide lights in \(name)" : "Show lights in \(name)")
                    rowContent
                }
                if expanded {
                    ForEach(Array(members.enumerated()), id: \.element.id) { index, member in
                        HomeLightMemberRow(device: member, number: index + 1)
                    }
                }
            }
            .help(name)
        } else {
            rowContent
        }
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            HomeRowLabel(systemName: isLight ? "lightbulb.fill" : (device?.kind.iconName ?? "lightbulb.fill"),
                         state: rowState, title: title, subtitle: subtitle,
                         battery: unavailable ? nil : device.flatMap { store.batteryPercent($0) })
            Spacer(minLength: 12)
            control.disabled(unavailable)
        }
    }

    // MARK: State and subtitle

    private var state: DeviceState? { device.map { store.state(for: $0) } }

    private var rowState: HomeRowState {
        if unavailable { return .unavailable }
        if let device, device.kind == .curtain {
            return store.isOpen(device) == true ? .on : .off
        }
        guard store.isOn(entry) else { return .off }
        guard isLight else { return .on }
        let rgb = isGroup ? GlowLook.rgb(members: entry.members, in: store)
                          : device.flatMap { GlowLook.rgb(store.briturnStatus[$0.id]) }
        return rgb.map { .lit(GlowLook.color($0)) } ?? .on
    }

    private var subtitle: String {
        if unavailable { return "Not responding" }
        let power = store.isOn(entry) ? "On" : "Off"
        if case .lightGroup(_, let members) = entry {
            let count = "\(members.count) light\(members.count == 1 ? "" : "s")"
            return [power, whiteOrColour(members), count].compactMap { $0 }.joined(separator: " · ")
        }
        guard let device, let state else { return power }
        if store.isKEF(device) {
            let standby = store.kefPower(for: device) == true ? "Active" : "Standby"
            let volume = store.kefState(for: device)?.volume.map { "volume \($0)" }
            return [standby, volume].compactMap { $0 }.joined(separator: " · ")
        }
        if store.isCast(device) {
            return store.castState(for: device)?.volume.map { "Volume \($0)%" } ?? device.kind.label
        }
        switch device.kind {
        case .light:
            return [power, whiteOrColour([device])].compactMap { $0 }.joined(separator: " · ")
        case .plug:
            return [power, state.watts.map { "\(DPSValue.format($0)) W" }].compactMap { $0 }.joined(separator: " · ")
        case .fan:
            let speed = state.fanSpeedKey == nil ? nil : "speed \(state.fanSpeed)"
            return [power, speed, fanMode(state)].compactMap { $0 }.joined(separator: " · ")
        case .curtain:
            return store.positionText(device) ?? state.curtainAction?.capitalized ?? device.kind.label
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
        guard let status = members.compactMap({ store.briturnStatus[$0.id] }).first(where: { $0.on }) else { return nil }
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

    // MARK: Control

    @ViewBuilder
    private var control: some View {
        if isLight {
            lightControl
        } else if let device, let state {
            if store.isKEF(device) {
                HomeKEFControl(device: device)
            } else if store.isCast(device) {
                HomeCastControl(device: device)
            } else {
                switch device.kind {
                case .curtain: HomeCurtainControl(device: device, state: state)
                case .fan: HomeFanControl(device: device, state: state)
                default: if hasPowerSwitch(device) { powerSwitch }
                }
            }
        }
    }

    /// dp 1 is a power switch only when it is a boolean dp (curtains use it for actions).
    private func hasPowerSwitch(_ device: Device) -> Bool {
        guard let first = device.spec?["1"] else { return true }
        return first.type.lowercased() == "boolean"
    }

    private var powerSwitch: some View {
        HomeRowSwitch(title: title, isOn: store.isOn(entry)) { on in
            Task {
                switch entry {
                case .lightGroup(let name, _): await store.dashboardGroupPower(name, to: on)
                case .device(let device): await store.dashboardPower(device, to: on)
                }
            }
        }
    }

    private var lightControl: some View {
        HStack(spacing: 12) {
            if isBriturn || state?.brightness != nil {
                HomeLevelSlider(value: brightnessValue, range: isBriturn ? 0...100 : DeviceState.brightnessRange,
                                active: store.isOn(entry),
                                label: "\(title) brightness",
                                text: { homePercent(isBriturn ? $0 : $0 / 10) }, commit: commitBrightness)
            }
            powerSwitch
        }
    }

    /// Briturn: percent (off lights show their last on level); Tuya: the raw dp value.
    private var brightnessValue: Double? {
        guard isBriturn else { return state?.brightness }
        let members = entry.members
        let lit = members.filter { store.briturnStatus[$0.id]?.on == true }
        let levels = (lit.isEmpty ? members : lit).compactMap { store.briturnDisplayBrightness($0.id) }
        return levels.isEmpty ? nil : levels.reduce(0, +) / Double(levels.count)
    }

    private func commitBrightness(_ value: Double) {
        Task {
            switch entry {
            case .lightGroup(let name, _): await store.dashboardGroupBrightness(name, Int(value.rounded()))
            case .device(let device):
                if isBriturn {
                    await store.dashboardBrightness(device, Int(value.rounded()))
                } else {
                    await store.dashboardTuyaLevel(device, dpId: CapabilityMap.Tuya.brightnessFallbackDp, raw: Int(value.rounded()))
                }
            }
        }
    }
}

/// One light inside an expanded group: "Light 1", id suffix and transport, level, small switch.
struct HomeLightMemberRow: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device
    let number: Int

    private var unavailable: Bool { store.isUnavailable(device) }

    private var transport: String {
        switch store.reachability(for: device) {
        case .wifi: return "Wi-Fi"
        case .bluetooth: return "Bluetooth"
        case .cloud: return "Cloud"
        case .offline: return "Not responding"
        }
    }

    private var state: HomeRowState {
        if unavailable { return .unavailable }
        guard store.isOn(device) else { return .off }
        return GlowLook.rgb(store.briturnStatus[device.id]).map { .lit(GlowLook.color($0)) } ?? .on
    }

    var body: some View {
        HStack(spacing: 12) {
            HomeRowLabel(systemName: "lightbulb.fill", state: state, title: "Light \(number)",
                         subtitle: unavailable ? "Not responding" : "\(String(device.id.suffix(4))) · \(transport)")
            Spacer(minLength: 12)
            HStack(spacing: 12) {
                HomeLevelSlider(value: store.briturnDisplayBrightness(device.id), range: 0...100, width: 110, active: store.isOn(device),
                                label: "Light \(number) brightness", text: homePercent) { value in
                    Task { await store.dashboardBrightness(device, Int(value.rounded())) }
                }
                HomeRowSwitch(title: "Light \(number)", isOn: store.isOn(device)) { on in
                    Task { await store.dashboardPower(device, to: on) }
                }
            }
            .disabled(unavailable)
        }
    }
}
