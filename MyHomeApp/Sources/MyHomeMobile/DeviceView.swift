import SwiftUI

struct DeviceView: View {
    @StateObject var model: DeviceModel

    var body: some View {
        List {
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
        .navigationTitle(model.row.device.name)
        .refreshable { await model.load() }
        .task { await model.load() }
    }
}
