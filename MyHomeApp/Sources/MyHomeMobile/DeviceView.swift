import SwiftUI

struct DeviceView: View {
    @StateObject var model: DeviceModel

    var body: some View {
        List {
            if let errorCode = model.errorCode {
                Section { Text(errorCode).foregroundStyle(.red) }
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

    /// Reads the cloud value; a flip publishes and re-reads (no local guess).
    private func binding(for control: BooleanControl) -> Binding<Bool> {
        Binding(
            get: { model.values[control.dpId] ?? false },
            set: { value in Task { await model.set(control, to: value) } })
    }
}
