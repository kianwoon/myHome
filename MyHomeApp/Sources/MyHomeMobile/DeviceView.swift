import SwiftUI

struct DeviceView: View {
    @StateObject var model: DeviceModel

    var body: some View {
        List {
            if let errorCode = model.errorCode {
                Section { Text(errorCode).foregroundStyle(.red) }
            }
            if model.controls.isEmpty {
                Section { Text(model.emptyMessage).foregroundStyle(.secondary) }
            }
            Section {
                ForEach(model.controls) { control in
                    Toggle(control.code, isOn: binding(for: control))
                        .disabled(model.busyDp != nil || model.values[control.dpId] == nil)
                }
            }
        }
        .navigationTitle(model.row.device.name)
        .refreshable { await model.load() }
        .task { await model.load() }
    }

    /// A flip publishes, shows the sent value, then confirms against the cloud.
    private func binding(for control: BooleanControl) -> Binding<Bool> {
        Binding(
            get: { model.values[control.dpId] ?? false },
            set: { value in Task { await model.set(control, to: value) } })
    }
}
