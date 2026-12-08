import SwiftUI
import TuyaCloud

/// The editable row for one writable datapoint: the control follows the
/// datapoint's kind. A flip or a pick publishes at once; a slider publishes
/// only when it is released.
struct DatapointRow: View {
    @ObservedObject var model: DeviceModel
    let control: DatapointControl

    private var current: TuyaJSON? { model.dpValues[control.dpId] }
    private var disabled: Bool { model.busyDp != nil || current == nil }

    var body: some View {
        switch control.kind {
        case .boolean:
            Toggle(control.label, isOn: Binding(
                get: { current?.boolValue ?? false },
                set: { value in Task { await model.set(dpId: control.dpId, value: .bool(value)) } }))
                .disabled(disabled)
        case .choice(let options):
            choice(options)
        case .number(let range):
            ValueSliderRow(label: control.label, range: range,
                           raw: current?.numberValue.map { Int($0.rounded()) }, disabled: disabled) { raw in
                Task { await model.set(dpId: control.dpId, value: .int(raw)) }
            }
        case .text:
            LabeledContent(control.label, value: model.displayText(for: control) ?? "")
        }
    }

    @ViewBuilder private func choice(_ options: [String]) -> some View {
        let selection = Binding<String>(
            get: { current?.stringValue ?? "" },
            set: { value in Task { await model.set(dpId: control.dpId, value: .string(value)) } })
        if options.count <= model.segmentedPickerMaxOptions {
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

/// A slider over a Value datapoint's range, shown on the scaled axis. The
/// dragged position is local; `onRelease` gets the snapped raw value once.
struct ValueSliderRow: View {
    let label: String
    let range: TuyaValueRange
    /// Latest raw value from the model; nil until the device status is read.
    let raw: Int?
    let disabled: Bool
    let onRelease: (Int) -> Void

    @State private var draft: Double = 0
    @State private var dragging = false

    var body: some View {
        VStack(alignment: .leading) {
            LabeledContent(label, value: range.formatted(raw: range.snappedRaw(fromDisplay: draft)))
            Slider(value: $draft, in: range.displayMin...range.displayMax, step: range.displayStep,
                   onEditingChanged: { editing in
                dragging = editing
                if !editing { onRelease(range.snappedRaw(fromDisplay: draft)) }
            })
            .disabled(disabled)
        }
        .onAppear { sync() }
        .onChange(of: raw) { _ in if !dragging { sync() } }
        // A failed publish leaves the model value unchanged: snap the thumb back.
        .onChange(of: disabled) { isDisabled in if !isDisabled && !dragging { sync() } }
    }

    private func sync() {
        if let raw = raw { draft = range.display(raw) }
    }
}
