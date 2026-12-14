import CastControl
import KEFControl
import SwiftUI

/// Add a speaker: the KEF and Google Cast ones Bonjour finds on this network
/// (a KEF one verified by a read-only identity read), or a KEF IPv4 address
/// typed by hand. Also lists the saved speakers so one can be removed. Local
/// setup only; the speaker itself is never changed.
struct AddSpeakerView: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    @Environment(\.dismiss) private var dismiss
    @State private var found: [KEFDiscoveredSpeaker] = []
    @State private var foundCast: [CastDiscoveredSpeaker] = []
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
            .glowForm()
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
        GlowSection {
            GlassTextField("speaker.add.name", text: $name)
            Picker("speaker.add.room", selection: $room) {
                Text("speaker.add.room.none").tag("")
                ForEach(context.tuyaRoomNames, id: \.self) { Text($0).tag($0) }
            }
        } footer: { Text("speaker.add.optional") }
    }

    private var discoverySection: some View {
        GlowSection("speaker.add.found") {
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
            ForEach(foundCast) { speaker in
                HStack {
                    Image(systemName: layout.speakerSymbol)
                    VStack(alignment: .leading) {
                        Text(speaker.name)
                        if !speaker.model.isEmpty {
                            Text(speaker.model).font(.caption).foregroundStyle(.secondary)
                        }
                        if speaker.isGroup {
                            Text("speaker.add.group").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if context.casts.record(CastProtocol.idPrefix + speaker.deviceID) != nil {
                        Text("speaker.add.added").foregroundStyle(.secondary)
                    } else {
                        Button("speaker.add.button") { addCast(speaker) }
                    }
                }
            }
            if scanned, found.isEmpty, foundCast.isEmpty, !scanning {
                Text("speaker.add.none").font(.footnote).foregroundStyle(.secondary)
            }
            Button("speaker.add.scan") { Task { await scan() } }.disabled(scanning)
        }
    }

    private var manualSection: some View {
        GlowSection {
            Toggle("speaker.add.manual", isOn: $manual)
            if manual {
                GlassTextField("speaker.add.address", text: $address)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: address) { _, _ in identity = nil; message = nil }
                if !address.isEmpty, !addressValid {
                    Label(KEFError.invalidAddress.message, systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(Color.glow(.dangerText))
                }
                Button("speaker.add.test") { Task { await test() } }.disabled(!addressValid || testing)
                if let message {
                    Label(message, systemImage: failed ? "xmark.octagon" : "checkmark.circle")
                        .font(.footnote).foregroundStyle(failed ? Color.glow(.dangerText) : Color.primary)
                }
                if let identity {
                    Button("speaker.add.button") { add(identity, address: address) }
                }
            }
        }
    }

    @ViewBuilder private var savedSection: some View {
        let saved = context.speakers.sortedRecords
        let savedCast = context.casts.sortedRecords
        if !saved.isEmpty || !savedCast.isEmpty {
            GlowSection("speaker.add.saved") {
                ForEach(saved) { record in
                    VStack(alignment: .leading) {
                        Text(record.name)
                        Text(record.address).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    for index in offsets { context.speakers.remove(saved[index].id) }
                }
                ForEach(savedCast) { record in
                    VStack(alignment: .leading) {
                        Text(record.name)
                        if !record.model.isEmpty {
                            Text(record.model).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    for index in offsets { context.casts.remove(savedCast[index].id) }
                }
            }
        }
    }

    // MARK: Actions

    private func scan() async {
        scanning = true
        defer { scanning = false; scanned = true }
        async let kef = KEFDiscovery.discover()
        async let cast = CastSpeakerDiscovery.discover(timeout: context.casts.config.discoveryTimeout)
        (found, foundCast) = await (kef, cast)
    }

    private func addCast(_ speaker: CastDiscoveredSpeaker) {
        let record = context.casts.add(speaker.record(room: room, name: name))
        Task { await context.casts.refresh(record.id, manual: true) }
        dismiss()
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
