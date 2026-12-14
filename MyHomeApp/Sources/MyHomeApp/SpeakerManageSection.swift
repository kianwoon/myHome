// Speaker housekeeping in the details inspector (it replaces the old speaker detail
// panels): identity, last update, refresh, edit connection, and remove from MyHome.
// Controls stay in KEFControls / CastControls; this adds only what they lack.
import SwiftUI
import MyHomeCore

struct SpeakerManageSection: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device
    @State private var editing: KEFSpeakerRecord?
    @State private var confirmRemove = false
    @State private var refreshing = false
    @State private var name = ""

    var body: some View {
        Group {
            if store.isKEF(device) {
                kefSection
            } else {
                castSection
            }
        }
        .onAppear { name = device.name }
    }

    /// The speaker's name lives in MyHome's own record; Return saves it.
    private var nameField: some View {
        TextField("Name", text: $name).onSubmit {
            if store.isKEF(device) {
                store.updateKEFSpeaker(id: device.id, name: name)
            } else {
                store.updateCastSpeaker(id: device.id, name: name)
            }
        }
    }

    // MARK: KEF

    @ViewBuilder
    private var kefSection: some View {
        Section("Speaker details") {
            nameField
            if let record = store.kefRecord(for: device) {
                LabeledContent("Model", value: record.identity.model)
                LabeledContent("Firmware", value: record.identity.firmware.isEmpty ? "–" : record.identity.firmware)
                LabeledContent("Address", value: record.address)
            }
            LabeledContent("Last update", value: lastKEFUpdate)
            HStack {
                Button(refreshing ? "Refreshing…" : "Refresh") {
                    refreshing = true
                    Task { await store.refreshKEF(device.id, manual: true, userInitiated: true); refreshing = false }
                }.disabled(refreshing)
                Button("Edit Connection") { editing = store.kefRecord(for: device) }
                Spacer()
                Button("Remove from MyHome", role: .destructive) { confirmRemove = true }
            }
            .controlSize(.small)
        }
        .sheet(item: $editing) { AddKEFSpeakerView(editing: $0).environmentObject(store) }
        .confirmationDialog("Remove \(device.name) from MyHome?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { store.removeKEFSpeaker(id: device.id) }
        } message: { Text("Only MyHome's local setup is deleted. The speaker is not reset or unpaired.") }
    }

    private var lastKEFUpdate: String {
        guard let last = store.kefReading(for: device)?.lastSuccess else { return "Never" }
        return last.formatted(date: .omitted, time: .standard)
    }

    // MARK: Google Cast

    @ViewBuilder
    private var castSection: some View {
        Section("Speaker details") {
            nameField
            if let record = store.castRecord(for: device) {
                LabeledContent("Model", value: record.model.isEmpty ? "–" : record.model)
                LabeledContent("Device ID", value: record.deviceID)
            }
            CastPresetEditor()
            HStack {
                Button("Refresh") {
                    refreshing = true
                    Task { await store.refreshCast(device.id, manual: true); refreshing = false }
                }.disabled(refreshing)
                Spacer()
                Button("Remove…", role: .destructive) { confirmRemove = true }
            }
            .controlSize(.small)
            Text("Removing only forgets this speaker in MyHome; the speaker itself is untouched.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .confirmationDialog("Remove \(device.name)?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { store.removeCastSpeaker(id: device.id) }
        }
    }
}
