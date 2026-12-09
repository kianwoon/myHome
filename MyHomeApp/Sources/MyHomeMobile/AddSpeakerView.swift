import KEFControl
import SwiftUI

/// Add a KEF speaker: the ones Bonjour finds on this network (each verified
/// by a read-only identity read), or an IPv4 address typed by hand. Also
/// lists the saved speakers so one can be removed. Local setup only; the
/// speaker itself is never changed.
struct AddSpeakerView: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    @Environment(\.dismiss) private var dismiss
    @State private var found: [KEFDiscoveredSpeaker] = []
    @State private var scanning = false
    @State private var scanned = false
    @State private var manual = false
    @State private var address = ""
    @State private var name = ""
    @State private var room = ""
    @State private var identity: KEFIdentity?
    @State private var testing = false
    @State private var message: String?
    @State private var failed = false

    private var addressValid: Bool { KEFClient.isValidIPv4(address) }

    var body: some View {
        NavigationStack {
            Form {
                detailsSection
                discoverySection
                manualSection
                savedSection
            }
            .navigationTitle("speaker.add.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("accounts.done") { dismiss() }
                }
            }
        }
        .task { await scan() }
    }

    // MARK: Sections

    private var detailsSection: some View {
        Section {
            TextField("speaker.add.name", text: $name)
            Picker("speaker.add.room", selection: $room) {
                Text("speaker.add.room.none").tag("")
                ForEach(context.tuyaRoomNames, id: \.self) { Text($0).tag($0) }
            }
        } footer: { Text("speaker.add.optional") }
    }

    private var discoverySection: some View {
        Section("speaker.add.found") {
            if scanning {
                HStack { ProgressView(); Text("speaker.add.looking") }
            }
            ForEach(found) { speaker in
                HStack {
                    Image(systemName: layout.speakerSymbol)
                    VStack(alignment: .leading) {
                        Text(speaker.identity.model)
                        Text(speaker.address).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if context.speakers.record(speaker.id) != nil {
                        Text("speaker.add.added").foregroundStyle(.secondary)
                    } else {
                        Button("speaker.add.button") {
                            add(speaker.identity, address: speaker.address)
                        }
                    }
                }
            }
            if scanned, found.isEmpty, !scanning {
                Text("speaker.add.none").font(.footnote).foregroundStyle(.secondary)
            }
            Button("speaker.add.scan") { Task { await scan() } }.disabled(scanning)
        }
    }

    private var manualSection: some View {
        Section {
            Toggle("speaker.add.manual", isOn: $manual)
            if manual {
                TextField("speaker.add.address", text: $address)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: address) { _, _ in identity = nil; message = nil }
                if !address.isEmpty, !addressValid {
                    Label(KEFError.invalidAddress.message, systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.red)
                }
                Button("speaker.add.test") { Task { await test() } }.disabled(!addressValid || testing)
                if let message {
                    Label(message, systemImage: failed ? "xmark.octagon" : "checkmark.circle")
                        .font(.footnote).foregroundStyle(failed ? .red : .green)
                }
                if let identity {
                    Button("speaker.add.button") { add(identity, address: address) }
                }
            }
        }
    }

    @ViewBuilder private var savedSection: some View {
        let saved = context.speakers.sortedRecords
        if !saved.isEmpty {
            Section("speaker.add.saved") {
                ForEach(saved) { record in
                    VStack(alignment: .leading) {
                        Text(record.name)
                        Text(record.address).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    for index in offsets { context.speakers.remove(saved[index].id) }
                }
            }
        }
    }

    // MARK: Actions

    private func scan() async {
        scanning = true
        defer { scanning = false; scanned = true }
        found = await KEFDiscovery.discover()
    }

    private func test() async {
        testing = true
        defer { testing = false }
        do {
            identity = try await context.speakers.testConnection(address: address)
            failed = false
            message = String(localized: "speaker.add.connected")
        } catch {
            identity = nil
            failed = true
            message = (error as? KEFError)?.message ?? String(localized: "speaker.add.failed")
        }
    }

    private func add(_ identity: KEFIdentity, address: String) {
        let record = context.speakers.add(identity: identity, address: address, name: name, room: room)
        Task { await context.speakers.refresh(record.id, manual: true) }
        dismiss()
    }
}
