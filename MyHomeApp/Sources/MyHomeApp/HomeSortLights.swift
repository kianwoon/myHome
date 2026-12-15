// The Mac's offer to put light groups in rooms, the same flow as the iPhone and iPad Rooms tab
// (SortLightsBanner / SortLightsSheet in MyHomeMobile): a one-line offer while any light group has
// no room, and a sheet with every such group preselected from its name by `RoomSuggestion`.
// Nothing is written until Apply; Cancel discards.
import SwiftUI
import MyHomeCore
import BriturnCloud

extension DeviceStore {
    /// Every room in use (Tuya devices and light groups), sorted for pickers.
    var roomOptions: [String] {
        Set(roomNames).union(HomeLayout.app.rooms(devices))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

/// Shown while any light group has no room and there are rooms to put it in.
struct SortLightsOffer: View {
    @EnvironmentObject private var store: DeviceStore
    @State private var showSheet = false

    var body: some View {
        let groups = HomeLayout.app.unassignedLightGroups(store.devices)
        if !groups.isEmpty, !store.roomOptions.isEmpty {
            HomeGroupBox(title: "Rooms") {
                HStack(spacing: 12) {
                    Label("\(groups.count) light group\(groups.count == 1 ? " has" : "s have") no room yet. MyHome can suggest one from each name.",
                          systemImage: "lightbulb.2")
                    Spacer(minLength: 12)
                    Button("Sort Lights into Rooms…") { showSheet = true }
                        .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .sheet(isPresented: $showSheet) { SortLightsSheet(groups: groups, rooms: store.roomOptions) }
        }
    }
}

/// Every unassigned light group with a room picker, seeded once from `RoomSuggestion`.
struct SortLightsSheet: View {
    @EnvironmentObject private var store: DeviceStore
    @Environment(\.dismiss) private var dismiss
    let groups: [HomeEntry]
    let rooms: [String]
    /// Group id to chosen room; a group with no entry stays out of a room.
    @State private var choices: [String: String]
    @State private var applying = false

    init(groups: [HomeEntry], rooms: [String]) {
        self.groups = groups
        self.rooms = rooms
        var seeded: [String: String] = [:]
        for group in groups {
            if case .lightGroup(let name, _) = group,
               let room = RoomSuggestion.suggest(groupName: name, rooms: rooms) {
                seeded[group.id] = room
            }
        }
        _choices = State(initialValue: seeded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sort Lights into Rooms").font(.headline).padding([.top, .horizontal], 20)
            Text("Each room is suggested from the group's name. Check them, then Apply.")
                .foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 4)
            Form {
                ForEach(groups) { group in
                    Picker(selection: binding(group)) {
                        Text("No room").tag(String?.none)
                        ForEach(rooms, id: \.self) { Text($0).tag(String?.some($0)) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(store.title(for: group))
                            Text("\(group.members.count) light\(group.members.count == 1 ? "" : "s")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(applying || choices.isEmpty)
            }
            .padding(20)
        }
        .frame(minWidth: 480, idealWidth: 520, minHeight: 420, idealHeight: 560)
    }

    private func binding(_ group: HomeEntry) -> Binding<String?> {
        Binding(get: { choices[group.id] }, set: { choices[group.id] = $0 })
    }

    /// Assigns each group whose choice is a room; a group left on "No room" is not touched.
    private func apply() {
        applying = true
        let chosen = groups.compactMap { group in choices[group.id].map { (group.members, $0) } }
        Task {
            for (members, room) in chosen { _ = await store.setRoom(members: members, room: room) }
            dismiss()
        }
    }
}
