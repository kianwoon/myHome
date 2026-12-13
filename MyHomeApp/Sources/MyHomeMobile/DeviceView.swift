import SwiftUI

struct DeviceView: View {
    @StateObject var model: DeviceModel
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        List {
            if model.bleReachable {
                Section {
                    Label("device.ble.reachable", systemImage: "antenna.radiowaves.left.and.right")
                        .foregroundStyle(.green)
                }
            }
            if let errorCode = model.errorCode {
                Section { Text(errorCode).foregroundStyle(.red) }
            }
            if model.datapoints.isEmpty {
                Section { Text(model.emptyMessage).foregroundStyle(.secondary) }
            }
            if !model.writableDatapoints.isEmpty {
                Section("device.section.controls") {
                    ForEach(model.writableDatapoints) { control in
                        DatapointRow(model: model, control: control)
                    }
                }
            }
            Section {
                NavigationLink("device.schedules") {
                    ScheduleListView(model: model.makeScheduleModel(), actions: model.writableDatapoints)
                }
            }
            if !model.statusDatapoints.isEmpty {
                Section("device.section.status") {
                    ForEach(model.statusDatapoints) { control in
                        LabeledContent(control.label, value: model.displayText(for: control) ?? "")
                    }
                }
            }
        }
        .navigationTitle(model.deviceName)
        .refreshable { await model.load() }
        .task { await model.load() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("device.rename") { newName = model.deviceName; renaming = true }
            }
        }
        .alert("device.rename", isPresented: $renaming) {
            TextField("device.rename.prompt", text: $newName)
            Button("device.rename.save") { let name = newName; Task { await model.rename(to: name) } }
            Button("common.cancel", role: .cancel) { }
        }
    }
}
