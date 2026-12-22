import SwiftUI

struct DeviceView: View {
    @StateObject var model: DeviceModel
    @State private var renaming = false
    @State private var newName = ""
    /// The Wi-Fi sheet's model while it is open (its password field lives in the sheet only).
    @State private var wifi: WifiConnectModel?
    /// Hides a quiet device from Home (and leaves the page); nil where there is no Home to hide it from.
    var onHideFromHome: (() -> Void)?

    var body: some View {
        List {
            // Control first (with how the last tap ended), then the Connection section, then the rest.
            if model.powerControl != nil { DevicePowerSection(model: model) }
            DeviceConnectionSection(model: model, onConnectWifi: { wifi = model.makeWifiModel() },
                                    onHideFromHome: onHideFromHome)
            if let errorCode = model.errorCode, errorCode != DeviceModel.notConfirmedCode {
                GlowSection { Text(errorCode).foregroundStyle(Color.glow(.dangerText)) }
            }
            if model.datapoints.isEmpty {
                GlowSection { Text(model.emptyMessage).foregroundStyle(.glassSubtext) }
            }
            if let translator = model.translator { TranslateNamesRow(translator: translator, names: model.untranslatedNames) }
            // The power switch is the card at the top, so it is not listed twice.
            let listed = model.writableDatapoints.filter { $0.dpId != model.powerControl?.dpId }
            if !listed.isEmpty {
                GlowSection("device.section.controls") {
                    ForEach(listed) { control in
                        DatapointRow(model: model, control: control)
                    }
                }
            }
            GlowSection {
                Menu {
                    if let rooms = model.rooms {
                        ForEach(rooms) { room in
                            Button {
                                Task { await model.move(to: room) }
                            } label: {
                                if room.name == model.roomName {
                                    Label(room.name, systemImage: "checkmark")
                                } else {
                                    Text(room.name)
                                }
                            }
                        }
                    }
                } label: {
                    LabeledContent("device.room") {
                        if model.moving {
                            ProgressView()
                        } else {
                            Text(model.roomName ?? String(localized: "device.room.none"))
                        }
                    }
                }
                .disabled(model.rooms?.isEmpty ?? true)
                NavigationLink("device.schedules") {
                    ScheduleListView(model: model.makeScheduleModel(), actions: model.settableDatapoints)
                }
            }
            if !model.statusDatapoints.isEmpty {
                GlowSection("device.section.status") {
                    ForEach(model.statusDatapoints) { control in
                        LabeledContent(control.label, value: model.displayText(for: control) ?? "")
                    }
                }
            }
        }
        .glowForm()
        .glowTitle(Text(verbatim: model.deviceName))
        .refreshable { await model.checkAgain() }
        .task {
            // A page opening is one of the three moments that read over Bluetooth (R7).
            await model.openPage()
            await model.loadRooms()
            await model.pollStatusWhileShown()
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("device.rename") { newName = model.deviceName; renaming = true }
            }
        }
        .sheet(isPresented: Binding(get: { wifi != nil }, set: { if !$0 { wifi = nil } })) {
            if let wifi { WifiConnectView(model: wifi) { self.wifi = nil } }
        }
        .alert("device.rename", isPresented: $renaming) {
            TextField("device.rename.prompt", text: $newName)
            Button("device.rename.save") { let name = newName; Task { await model.rename(to: name) } }
            Button("common.cancel", role: .cancel) { }
        }
    }
}
