// Tuya part of the inspector. Sections follow one data rule: every reported dp
// is a Setting (declared writable control: enum -> Picker, bool -> Toggle,
// unitless number -> Slider), a Reading (a measurement: the dp declares a unit)
// or hidden (read-only without a unit). Labels are the device's own declared dp
// codes; nothing is renamed or hand-listed.
import SwiftUI
import MyHomeCore

struct InspectorTuyaSections: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device

    private var state: DeviceState { store.state(for: device) }

    /// dp 1 is the header's power switch, so it is neither a reading nor a setting.
    /// A number that declares a unit is a reading, not a slider.
    private var settings: [Capability] { state.controlCapabilities.filter { !$0.isMeasurement } }

    /// Reported dps whose declaration marks them as measurements (unit declared).
    private var readings: [(key: String, label: String, value: String)] {
        device.capabilities.compactMap { capability in
            guard capability.dpId != "1", capability.isMeasurement,
                  let value = state.dps[capability.dpId] else { return nil }
            return (capability.dpId, capability.displayName, capability.formatted(value))
        }
    }

    var body: some View {
        if !readings.isEmpty {
            Section("Readings") {
                ForEach(readings, id: \.key) { reading in
                    LabeledContent(reading.label) {
                        Text(reading.value).monospacedDigit().textSelection(.enabled)
                    }
                }
            }
        }
        if !settings.isEmpty {
            Section("Settings") {
                ForEach(settings) { capability in
                    InspectorSettingRow(device: device, state: state, capability: capability)
                }
            }
        }
        if readings.isEmpty && settings.isEmpty {
            Section {
                Text(store.isLoadingStatus(device) ? "Loading…" : "No DPS reported yet.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// One writable dp, drawn as a native Form row.
private struct InspectorSettingRow: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device
    let state: DeviceState
    let capability: Capability

    @State private var number: Double = 0
    @State private var editing = false
    /// The action option waiting for the owner's confirmation.
    @State private var pendingOption: String?

    private static let countdownPresets: [Int] = [0, 900, 1800, 3600, 7200, 14400, 28800]
    private static let inchingPresets: [Int] = [60, 300, 600, 900, 1800, 3600]

    var body: some View {
        Group {
            switch capability.kind {
            case .boolean: boolRow
            case .enumeration: enumRow
            case .integer: capability.code.lowercased().contains("countdown") ? AnyView(countdownRow) : AnyView(numberRow)
            case .other: if capability.isInching { inchingRow }
            }
        }
        .disabled(store.isUnavailable(device))
    }

    private func write(_ value: DPSValue, raw: Any) {
        Task {
            await store.dashboardSetSpecDps(device, dpId: capability.dpId, code: capability.code, value: value, raw: raw)
        }
    }

    // MARK: Boolean / enum

    private var boolRow: some View {
        Toggle(capability.displayName, isOn: Binding(
            get: { state.dps[capability.dpId]?.boolValue ?? false },
            set: { write(.bool($0), raw: $0) }
        ))
        .toggleStyle(.switch)
    }

    /// A reported value outside the declared range stays visible as its own option.
    private var enumOptions: [String] {
        guard let current = state.dps[capability.dpId]?.stringValue, !current.isEmpty,
              !capability.range.contains(current) else { return capability.range }
        return capability.range + [current]
    }

    /// An action dp (MacTheme.plist "actionCodes"): a picker would swallow a press on the option the dp
    /// already holds, so each option is a momentary button, never shown as selected. Each press confirms,
    /// then sends once (no optimistic paint, no resend) and re-reads the status; the configured status dp
    /// shows as live feedback.
    private var actionRow: some View {
        let rules = MacTheme.actionRules
        let statusId = rules.statusCode(forAction: capability.code).flatMap { state.dpId(forCode: $0) }
        let status = statusId.flatMap { state.dps[$0]?.stringValue }
        return LabeledContent(capability.displayName) {
            HStack {
                if let status { Text(status.capitalized).foregroundStyle(.secondary) }
                ForEach(capability.range, id: \.self) { option in
                    Button(option.capitalized) { pendingOption = option }
                }
            }
        }
        .confirmationDialog(capability.displayName, isPresented: Binding(
            get: { pendingOption != nil }, set: { if !$0 { pendingOption = nil } }), titleVisibility: .visible) {
            if let option = pendingOption {
                Button(option.capitalized) {
                    Task {
                        await store.setDps(device, [capability.dpId: option])
                        await store.loadStatus(for: device, force: true)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var enumRow: some View {
        if MacTheme.actionRules.isAction(code: capability.code) { return AnyView(actionRow) }
        return AnyView(pickerRow)
    }

    private var pickerRow: some View {
        Picker(capability.displayName, selection: Binding(
            get: { state.dps[capability.dpId]?.stringValue ?? capability.range.first ?? "" },
            set: { write(.string($0), raw: $0) }
        )) {
            ForEach(enumOptions, id: \.self) { value in
                Text(capability.range.contains(value) ? value.capitalized : "\(value.capitalized) (custom)").tag(value)
            }
        }
    }

    // MARK: Numbers

    /// Countdown dps are seconds: a preset menu, never a stepped slider.
    private var countdownRow: some View {
        let current = max(0, state.dps[capability.dpId]?.intValue ?? 0)
        let options = Self.countdownPresets.contains(current) ? Self.countdownPresets : Self.countdownPresets + [current]
        return Picker(capability.displayName, selection: Binding(
            get: { current },
            set: { seconds in
                Task {
                    await store.setDps(device, [capability.dpId: seconds],
                                       optimistic: [capability.dpId: .number(Double(seconds))])
                }
            }
        )) {
            ForEach(options, id: \.self) { seconds in
                Text(seconds == 0 ? "Off" : InchingSetting.durationLabel(seconds)).tag(seconds)
            }
        }
    }

    @ViewBuilder
    private var numberRow: some View {
        if let lower = capability.minValue, let upper = capability.maxValue {
            let range = lower...max(lower, upper)
            let step = capability.step
            LabeledContent(capability.displayName) {
                HStack(spacing: 8) {
                    slider(range: range, step: step)
                    Text(numberLabel).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(minWidth: 44, alignment: .trailing)
                }
            }
            .onAppear { number = state.dps[capability.dpId]?.doubleValue ?? lower }
            .onChange(of: state.dps[capability.dpId]?.doubleValue ?? lower) { newValue in
                if !editing { number = newValue }
            }
        }
    }

    /// Only small ranges keep tick marks (a stepped NSSlider lays out one per step).
    @ViewBuilder
    private func slider(range: ClosedRange<Double>, step: Double?) -> some View {
        let commit: (Bool) -> Void = { isEditing in
            editing = isEditing
            guard !isEditing else { return }
            number = SliderSteps.snap(value: number, range: range, step: step)
            let value = number
            Task { await store.setDps(device, [capability.dpId: value]) }
        }
        if SliderSteps.isDiscrete(range: range, step: step) {
            Slider(value: $number, in: range, step: max(step ?? 1, 0.1), onEditingChanged: commit)
        } else {
            Slider(value: $number, in: range, onEditingChanged: commit)
        }
    }

    private var numberLabel: String {
        let text = capability.displayNumber(number)
        guard let unit = capability.unit, !unit.isEmpty else { return text }
        return "\(text) \(unit)"
    }

    // MARK: Auto-off (inching)

    @ViewBuilder
    private var inchingRow: some View {
        let setting = state.dps[capability.dpId]?.stringValue.flatMap { InchingSetting(base64: $0) }
        Toggle("Auto-off (inching)", isOn: Binding(
            get: { setting?.enabled ?? false },
            set: { newValue in
                var next = setting ?? InchingSetting(enabled: newValue, seconds: Self.inchingPresets[0])
                next.enabled = newValue
                writeInching(next)
            }
        ))
        .toggleStyle(.switch)
        if let setting {
            let options = Self.inchingPresets.contains(setting.seconds)
                ? Self.inchingPresets : Self.inchingPresets + [setting.seconds]
            Picker("Turn off after", selection: Binding(
                get: { setting.seconds },
                set: { seconds in
                    var next = setting
                    next.seconds = seconds
                    writeInching(next)
                }
            )) {
                ForEach(options, id: \.self) { Text(InchingSetting.durationLabel($0)).tag($0) }
            }
            .disabled(!setting.enabled)
        } else {
            LabeledContent("Turn off after") { Text("Not set").foregroundStyle(.secondary) }
        }
    }

    private func writeInching(_ setting: InchingSetting) {
        let encoded = setting.base64
        write(.string(encoded), raw: encoded)
    }
}
