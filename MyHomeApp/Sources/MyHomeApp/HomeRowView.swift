// One device row of the native window, made to sit in a HomeGroupBox: HomeRowLabel on the left, the
// device's control on the right. A light group is a collapsed DisclosureGroup
// whose members are indented sub-rows. All writes go through the DeviceStore
// calls the old cards use (DashboardWrites.swift); system colours only.
import SwiftUI
import MyHomeCore
import BriturnCloud
import HomeReach

struct HomeRowView: View {
    @EnvironmentObject private var store: DeviceStore
    let entry: HomeEntry

    /// Raw range of a Tuya light's brightness dp (same clamp as `DeviceState.brightness`).

    private var title: String { store.title(for: entry) }
    private var unavailable: Bool { store.isUnavailable(entry) }
    private var device: Device? { entry.device }
    private var isBriturn: Bool { entry.isBriturn }
    private var isLight: Bool { entry.isLight }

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
                         battery: unavailable ? nil : device.flatMap { store.batteryPercent($0) },
                         kind: isLight ? .light : device?.kind)
            Spacer(minLength: 12)
            control.disabled(unavailable)
        }
    }

    // MARK: State and subtitle

    private var state: DeviceState? { device.map { store.state(for: $0) } }

    private var rowState: HomeRowState { store.rowState(for: entry) }
    private var subtitle: String { store.subtitle(for: entry) }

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

    @ViewBuilder
    private var powerSwitch: some View {
        if let device, store.isPlainTuya(device) {
            TuyaPowerControl(device: device, compact: true)
        } else {
            HomeRowSwitch(title: title, isOn: store.isOn(entry)) { on in store.setPower(entry, on) }
        }
    }

    private var lightControl: some View {
        HStack(spacing: 12) {
            if isBriturn || state?.brightness != nil {
                HomeLevelSlider(value: brightnessValue, range: isBriturn ? LitBrightness.sliderRange : DeviceState.brightnessRange,
                                active: store.isOn(entry),
                                label: "\(title) brightness",
                                text: { homePercent(isBriturn ? $0 : $0 / 10) }, commit: commitBrightness)
            }
            powerSwitch
        }
    }

    private var brightnessValue: Double? { store.brightnessLevel(for: entry) }
    private func commitBrightness(_ value: Double) { store.commitBrightness(entry, value) }
}

/// One light inside an expanded group: "Light 1", id suffix and transport, level, small switch.
struct HomeLightMemberRow: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device
    let number: Int
    /// The slider's width inside the details panel; nil in a row, which takes `Glow.macTile` `rowSliderWidth`.
    var panelSliderWidth: CGFloat?

    private var sliderWidth: CGFloat? {
        panelSliderWidth ?? MacTheme.look.map { CGFloat($0.macTile.rowSliderWidth) }
    }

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
                         subtitle: unavailable ? (MacTheme.phrases?.deviceOfflineText ?? "Not responding")
                                               : "\(String(device.id.suffix(4))) · \(transport)")
                .layoutPriority(1)
            Spacer(minLength: 12)
            HStack(spacing: 12) {
                HomeLevelSlider(value: store.briturnDisplayBrightness(device.id), range: LitBrightness.sliderRange, width: sliderWidth ?? HomeLevelSlider.standardWidth, active: store.isOn(device),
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
