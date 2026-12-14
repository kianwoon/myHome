// baseline-guard:allow new spec-driven controls source, no prior baseline
import SwiftUI
import MyHomeCore

/// Renders one control per upstream-declared dp. Inferred controls live in
/// RichControlView and are shown only for dps the spec does not declare.
struct SpecControlsView: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device
    let state: DeviceState

    var body: some View {
        let controls = state.controlCapabilities
        if controls.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(controls) { capability in
                    CapabilityRow(device: device, state: state, capability: capability)
                }
            }
        }
    }

}

private struct CapabilityRow: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device
    let state: DeviceState
    let capability: Capability

    @State private var numberValue: Double = 0
    @State private var editingNumber = false

    var body: some View {
        switch capability.kind {
        case .boolean:
            Toggle(isOn: Binding(
                get: { state.dps[capability.dpId]?.boolValue ?? false },
                set: { newValue in
                    Task {
                        await store.dashboardSetSpecDps(device, dpId: capability.dpId, code: capability.code,
                                                        value: .bool(newValue), raw: newValue)
                    }
                }
            )) {
                Text(capability.displayName)
                    .font(.caption)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

        case .enumeration:
            HStack(spacing: 8) {
                Text(capability.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: {
                        state.dps[capability.dpId]?.stringValue
                            ?? capability.range.first
                            ?? ""
                    },
                    set: { newValue in
                        Task {
                            await store.dashboardSetSpecDps(device, dpId: capability.dpId, code: capability.code,
                                                            value: .string(newValue), raw: newValue)
                        }
                    }
                )) {
                    ForEach(enumOptions(capability), id: \.self) { value in
                        Text(enumLabel(value, in: capability)).tag(value)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
            }

        case .integer:
            // General rule: a stepped SwiftUI Slider becomes an AppKit slider
            // with (max-min)/step TICK MARKS, and AppKit rebuilds every tick
            // rect on each layout (NSSliderTickMarks._rebuildTickMarkRectCache).
            // Upstream declares dps like countdown_1 (0-86400s, step 1): a
            // stepped slider there is 86,400 tick rects per card per render —
            // the 100% CPU hang. So: countdown/timer dps are not sliders at
            // all, and any range whose tick count would exceed 100 renders
            // step-free (continuous, zero tick marks).
            if capability.code.lowercased().contains("countdown") {
                // Countdown dps get an explicit preset picker, never a stepped
                // slider: seconds are written directly, so no tick marks exist.
                CountdownPicker(device: device, state: state, capability: capability)
            } else if let lower = capability.minValue, let upper = capability.maxValue {
                // Invariant: a stepped SwiftUI Slider renders (max-min)/step
                // AppKit TICK MARKS, rebuilt on every layout pass — so only
                // SMALL ranges may be stepped; large ranges render
                // continuous (zero tick marks).
                let range = lower...max(lower, upper)
                let step = capability.step
                let commit: (Bool) -> Void = { editing in
                    editingNumber = editing
                    if !editing {
                        numberValue = SliderSteps.snap(value: numberValue, range: range, step: step)
                        let value = numberValue
                        Task { await store.setDps(device, [capability.dpId: value]) }
                    }
                }
                HStack(spacing: 8) {
                    Text(capability.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if SliderSteps.isDiscrete(range: range, step: step) {
                        Slider(value: $numberValue, in: range,
                               step: max(step ?? 1, 0.1), onEditingChanged: commit)
                            .controlSize(.mini)
                    } else {
                        // Many steps: continuous (no tick marks); snapped on commit.
                        Slider(value: $numberValue, in: range, onEditingChanged: commit)
                            .controlSize(.mini)
                    }
                    Text(numberLabel)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 46, alignment: .trailing)
                }
                .onAppear {
                    numberValue = state.dps[capability.dpId]?.doubleValue ?? lower
                }
                .onChange(of: state.dps[capability.dpId]?.doubleValue ?? lower) { newValue in
                    if !editingNumber {
                        numberValue = newValue
                    }
                }
            }

        default:
            if capability.isInching {
                InchingControl(device: device, state: state, capability: capability)
            } else {
                EmptyView()
            }
        }
    }

    private var numberLabel: String {
        // The slider works in raw units (what the device accepts); the label shows
        // the declared scale, so "Add ele" 16 at scale 3 reads 0.016 kwh, not 16.
        let text = capability.displayNumber(numberValue)
        if let unit = capability.unit, !unit.isEmpty {
            return "\(text) \(unit)"
        }
        return text
    }

    /// General rule: an enum picker must never go blank. A status value the
    /// spec's range does not include (degraded firmware, cloud fallback) is
    /// appended as its own option so the current state stays visible and a
    /// valid option is one click away.
    private func enumOptions(_ capability: Capability) -> [String] {
        let current = state.dps[capability.dpId]?.stringValue
        guard let current, !current.isEmpty else { return capability.range }
        return capability.range.contains(current)
            ? capability.range
            : capability.range + [current]
    }

    private func enumLabel(_ value: String, in capability: Capability) -> String {
        capability.range.contains(value)
            ? value.capitalized
            : "\(value.capitalized) (custom)"
    }
}

/// Preset timer control for spec-declared countdown dps. Values are written as
/// integer seconds through the normal setDps path; a status value that matches
/// no preset appears as its own option so the current setting stays visible.
private struct CountdownPicker: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device
    let state: DeviceState
    let capability: Capability

    private static let presets: [(seconds: Int, label: String)] = [
        (0, "Off"),
        (900, "15 min"),
        (1800, "30 min"),
        (3600, "1 h"),
        (7200, "2 h"),
        (14400, "4 h"),
        (28800, "8 h"),
    ]

    var body: some View {
        let current = max(0, state.dps[capability.dpId]?.intValue ?? 0)
        let options = Self.presets.contains { $0.seconds == current }
            ? Self.presets
            : Self.presets + [(current, InchingSetting.durationLabel(current))]

        HStack(spacing: 8) {
            Text(capability.displayName)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Picker("Timer", selection: Binding(
                get: { current },
                set: { seconds in
                    Task {
                        await store.setDps(
                            device,
                            [capability.dpId: seconds],
                            optimistic: [capability.dpId: .number(Double(seconds))]
                        )
                    }
                }
            )) {
                ForEach(options, id: \.seconds) { option in
                    Text(option.label).tag(option.seconds)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
        }
    }

}

/// Auto-off (inching) control for the spec-declared switch_inching String dp:
/// an on/off switch plus a preset duration menu. The dp is written as base64
/// (see InchingSetting); turning off keeps the seconds, and a device value that
/// matches no preset appears as its own option.
private struct InchingControl: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device
    let state: DeviceState
    let capability: Capability

    private static let presetSeconds: [Int] = [60, 300, 600, 900, 1800, 3600]
    private static let refreshSeconds: TimeInterval = 30

    var body: some View {
        let setting = state.dps[capability.dpId]?.stringValue.flatMap { InchingSetting(base64: $0) }
        let enabled = setting?.enabled ?? false
        let options = options(for: setting)

        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(
                get: { enabled },
                set: { newValue in
                    var next = setting ?? InchingSetting(enabled: newValue, seconds: Self.presetSeconds[0])
                    next.enabled = newValue
                    write(next)
                }
            )) {
                Text("Auto-off (inching)")
                    .font(.caption)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            HStack(spacing: 8) {
                Text("Turn off after")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let setting {
                    Picker("Duration", selection: Binding(
                        get: { setting.seconds },
                        set: { seconds in
                            var next = setting
                            next.seconds = seconds
                            write(next)
                        }
                    )) {
                        ForEach(options, id: \.self) { seconds in
                            Text(InchingSetting.durationLabel(seconds)).tag(seconds)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .disabled(!enabled)
                } else {
                    Text("Not set")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let setting {
                TimelineView(.periodic(from: .now, by: Self.refreshSeconds)) { context in
                    if let text = setting.timeLeftText(
                        poweredOnAt: store.powerOnTracker.poweredOnAt[device.id],
                        now: context.date,
                        isOn: state.dps["1"]?.boolValue ?? false
                    ) {
                        Text(text)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: "\(device.id)|\(state.dps["1"]?.boolValue ?? false)|\(setting?.base64 ?? "")") {
            await store.refreshPowerOnTime(device)
        }
    }

    private func options(for setting: InchingSetting?) -> [Int] {
        guard let setting, !Self.presetSeconds.contains(setting.seconds) else { return Self.presetSeconds }
        return Self.presetSeconds + [setting.seconds]
    }

    private func write(_ setting: InchingSetting) {
        let encoded = setting.base64
        Task {
            await store.dashboardSetSpecDps(device, dpId: capability.dpId, code: capability.code,
                                            value: .string(encoded), raw: encoded)
        }
    }
}
