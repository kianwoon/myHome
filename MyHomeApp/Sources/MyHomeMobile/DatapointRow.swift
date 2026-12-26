import PlugTimer
import SwiftUI
import TuyaCloud

/// The editable row for one writable datapoint: the control follows the
/// datapoint's kind. A flip or a pick publishes at once; a lone-option action
/// asks first; a value is read-only here and set from a sheet, so scrolling
/// the page can never move it.
struct DatapointRow: View {
    @ObservedObject var model: DeviceModel
    let control: DatapointControl
    @State private var confirmAction = false
    /// The action option waiting for the owner's confirmation.
    @State private var pendingOption: String?

    private var current: TuyaJSON? { model.dpValues[control.dpId] }
    /// Only an unread value locks a row: a write in flight never greys out the other controls
    /// (a curtain's Stop has to work while its Open is still being confirmed).
    private var disabled: Bool { current == nil }

    var body: some View {
        switch control.kind {
        case .boolean:
            Toggle(control.label, isOn: Binding(
                get: { current?.boolValue ?? false },
                set: { value in Task { await model.set(dpId: control.dpId, value: .bool(value)) } }))
                .disabled(disabled)
        case .choice(let options):
            choice(options)
        case .number(let range) where Countdown.isSeconds(code: control.code, unit: range.unit):
            TimerRow(title: control.label, rule: .countdown(maxSeconds: range.max),
                     current: current?.numberValue.map { Int($0.rounded()) }) { seconds in
                Task { await model.set(dpId: control.dpId, value: .int(seconds)) }
            }
        case .autoOff:
            AutoOffRows(encoded: current?.stringValue) { setting in
                Task { await model.set(dpId: control.dpId, value: .string(setting.base64)) }
            }
        case .number(let range):
            ValueSetRow(label: control.label, range: range,
                        raw: current?.numberValue.map { Int($0.rounded()) }, disabled: disabled) { raw in
                Task { await model.set(dpId: control.dpId, value: .int(raw)) }
            }
        case .text:
            LabeledContent(control.label, value: model.displayText(for: control) ?? "")
        }
    }

    /// An action dp: one momentary button per option, never shown as selected (the dp keeps its last
    /// value, so a picker would swallow a tap on it). Each press confirms, then sends once with no
    /// confirm-and-resend; the configured status dp shows beside the label as live feedback.
    private func actionRow(_ options: [String]) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(control.label) {
                if let status = model.actionStatus(for: control) { Text(status).foregroundStyle(.glassSubtext) }
            }
            HStack {
                ForEach(options, id: \.self) { option in
                    Button(TuyaDPSpec.readable(option)) { pendingOption = option }
                        .buttonStyle(.bordered)
                }
            }
        }
        .disabled(disabled)
        .confirmationDialog(control.label, isPresented: Binding(
            get: { pendingOption != nil }, set: { if !$0 { pendingOption = nil } }), titleVisibility: .visible) {
            if let option = pendingOption {
                Button(TuyaDPSpec.readable(option)) {
                    Task { await model.sendAction(dpId: control.dpId, value: .string(option)) }
                }
            }
            Button("common.cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private func choice(_ options: [String]) -> some View {
        let selection = Binding<String>(
            get: { current?.stringValue ?? "" },
            set: { value in Task { await model.set(dpId: control.dpId, value: .string(value)) } })
        if model.isAction(control) {
            actionRow(options)
        } else if options.count == 1, let only = options.first {
            // A lone option is an action: confirm before it reaches the device.
            LabeledContent(control.label) {
                Button(TuyaDPSpec.readable(only)) { confirmAction = true }
                    .buttonStyle(.borderless)
            }
            .disabled(disabled)
            .confirmationDialog(control.label, isPresented: $confirmAction, titleVisibility: .visible) {
                Button(TuyaDPSpec.readable(only)) {
                    Task { await model.set(dpId: control.dpId, value: .string(only)) }
                }
                Button("common.cancel", role: .cancel) {}
            }
        } else if options.count <= model.segmentedPickerMaxOptions {
            VStack(alignment: .leading) {
                Text(control.label)
                Picker(control.label, selection: selection) {
                    ForEach(options, id: \.self) { Text(TuyaDPSpec.readable($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .disabled(disabled)
        } else {
            Picker(control.label, selection: selection) {
                ForEach(options, id: \.self) { Text(TuyaDPSpec.readable($0)).tag($0) }
            }
            .pickerStyle(.menu)
            .disabled(disabled)
        }
    }
}

/// A Value datapoint in the list: label and current value only, no slider to
/// brush while scrolling. Tapping opens `ValueSetSheet`; `onSet` gets the
/// snapped raw value once, when Set is pressed.
struct ValueSetRow: View {
    let label: String
    let range: TuyaValueRange
    /// Latest raw value from the model; nil until the device status is read.
    let raw: Int?
    let disabled: Bool
    let onSet: (Int) -> Void

    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            LabeledContent(label, value: raw.map { range.formatted(raw: $0) } ?? "")
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .sheet(isPresented: $editing) {
            if let raw = raw {
                ValueSetSheet(label: label, range: range, raw: raw, onSet: onSet)
                    .presentationDetents([.medium])
            }
        }
    }
}

/// Adjusts a Value datapoint on its scaled axis. The slider only moves a local
/// draft; nothing is published until Set.
struct ValueSetSheet: View {
    let label: String
    let range: TuyaValueRange
    let raw: Int
    let onSet: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: Double = 0

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(label).font(.headline)
                Text(range.formatted(raw: range.snappedRaw(fromDisplay: draft)))
                    .font(.title2.monospacedDigit())
                Slider(value: $draft, in: range.displayMin...range.displayMax, step: range.displayStep)
                Spacer()
            }
            .padding()
            .glowForm()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("common.set") {
                        onSet(range.snappedRaw(fromDisplay: draft))
                        dismiss()
                    }
                }
            }
        }
        .onAppear { draft = range.display(raw) }
    }
}
