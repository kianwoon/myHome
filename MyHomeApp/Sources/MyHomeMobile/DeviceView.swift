import SwiftUI

struct DeviceView: View {
    @StateObject var model: DeviceModel
    @State private var renaming = false
    @State private var newName = ""
    /// The Wi-Fi sheet's model while it is open (its password field lives in the sheet only).
    @State private var wifi: WifiConnectModel?

    var body: some View {
        List {
            if model.isOffline {
                // A Tuya device from the cloud list connects over Wi-Fi; the list carries no other route.
                GlowSection {
                    Text("tile.offline").font(.footnote.weight(.semibold)).foregroundStyle(Color.glow(.dangerText))
                    OfflineNoteView(lastSeen: model.lastSeenOnline, links: [.wifi])
                }
            }
            if model.bleReachable {
                GlowSection {
                    Label("device.ble.reachable", systemImage: "antenna.radiowaves.left.and.right")
                    if model.canConnectWifi {
                        Button("device.wifi.connect") { wifi = model.makeWifiModel() }
                    }
                }
            }
            if let errorCode = model.errorCode {
                GlowSection { Text(errorCode).foregroundStyle(Color.glow(.dangerText)) }
            }
            if model.datapoints.isEmpty {
                GlowSection { Text(model.emptyMessage).foregroundStyle(.secondary) }
            }
            if let translator = model.translator { TranslateNamesRow(translator: translator, names: model.untranslatedNames) }
            if !model.writableDatapoints.isEmpty {
                GlowSection("device.section.controls") {
                    ForEach(model.writableDatapoints) { control in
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
        .navigationTitle(model.deviceName)
        .refreshable { await model.load() }
        .task {
            await model.load()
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
