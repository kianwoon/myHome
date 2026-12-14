import SwiftUI

/// Rooms tab, arranged like the desktop: Tuya rooms, then Briturn light
/// groups, then devices in no room, each under its own header. A card opens
/// the room; its switch drives the whole room. A Rooms / Types picker switches
/// to device tiles grouped by type instead (see `HomeTypeGroup`). The search
/// bar narrows the rooms by name and lists the devices and light groups whose
/// name (or one of whose lights' names) matches, wherever they live.
struct RoomsTab: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    @State private var query = ""
    @State private var showAddSpeaker = false
    @State private var showNearby = false
    @AppStorage("roomsGrouping") private var grouping: RoomsGrouping = .rooms
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: layout.gridSpacing) {
                    if trimmedQuery.isEmpty {
                        groupingPicker
                        switch grouping {
                        case .rooms: allRooms
                        case .types: allTypes
                        }
                    } else {
                        searchResults(trimmedQuery)
                    }
                }
                .padding(layout.gridSpacing)
                if context.rooms.isEmpty {
                    if context.tuya?.loading == true || context.briturn.loading {
                        ProgressView()
                    } else {
                        Text("rooms.none").foregroundStyle(.secondary)
                    }
                }
                ErrorLines(context: context)
            }
            .navigationTitle("tab.rooms")
            .navigationDestination(for: String.self) { id in
                RoomDetailView(context: context, roomID: id, layout: layout)
            }
            .refreshable { await context.refresh(userInitiated: true) }
            .searchable(text: $query, prompt: Text("rooms.search"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showAddSpeaker = true } label: { Label("speaker.add", systemImage: "hifispeaker") }
                        Button { showNearby = true } label: {
                            Label("nearby.title", systemImage: "antenna.radiowaves.left.and.right")
                        }
                    } label: { Label("rooms.add", systemImage: "plus") }
                }
            }
            .sheet(isPresented: $showAddSpeaker) { AddSpeakerView(context: context, layout: layout) }
            .sheet(isPresented: $showNearby) { NearbyBluetoothView(context: context) }
        }
    }

    @ViewBuilder private var allRooms: some View {
        ForEach(HomeRoom.Section.allCases, id: \.self) { section in
            let rooms = context.rooms.filter { $0.section == section }
            if !rooms.isEmpty {
                Text(Self.header(section)).font(.title3.weight(.semibold))
                roomGrid(rooms)
            }
        }
    }

    private var groupingPicker: some View {
        Picker("rooms.groupBy", selection: $grouping) {
            ForEach(RoomsGrouping.allCases, id: \.self) { option in
                Text(Self.title(option)).tag(option)
            }
        }
        .pickerStyle(.segmented)
    }

    /// Every device, light group and speaker as tiles, one section per type.
    @ViewBuilder private var allTypes: some View {
        ForEach(HomeTypeGroup.build(context.allItems, types: layout.categoryTypes ?? [:])) { group in
            Label { Self.header(group.kind) } icon: { Image(systemName: icon(for: group)) }
                .font(.title3.weight(.semibold))
            tileGrid(group.items)
        }
    }

    @ViewBuilder private func searchResults(_ text: String) -> some View {
        let rooms = context.rooms.filter { $0.displayName.localizedStandardContains(text) }
        let items = context.allItems.filter { Self.matches($0, text) }
        if !rooms.isEmpty {
            Text("rooms.title").font(.title3.weight(.semibold))
            roomGrid(rooms)
        }
        if !items.isEmpty {
            Text("rooms.search.devices").font(.title3.weight(.semibold))
            tileGrid(items)
        }
        if rooms.isEmpty && items.isEmpty {
            ContentUnavailableView.search(text: text)
        }
    }

    private func roomGrid(_ rooms: [HomeRoom]) -> some View {
        LazyVGrid(columns: layout.roomColumns(sizeClass), spacing: layout.gridSpacing) {
            ForEach(rooms) { room in
                RoomCard(context: context, room: room, layout: layout)
            }
        }
    }

    private func tileGrid(_ items: [HomeItem]) -> some View {
        LazyVGrid(columns: layout.tileColumns(sizeClass), spacing: layout.gridSpacing) {
            ForEach(items) { item in
                ItemTile(context: context, item: item, layout: layout)
            }
        }
    }

    /// A type's header symbol: its first item's icon, else the generic device one.
    private func icon(for group: HomeTypeGroup) -> String {
        group.items.first.map(layout.icon(for:)) ?? layout.genericDeviceIcon
    }

    /// An item matches on its own title; a light group also on any light's name.
    static func matches(_ item: HomeItem, _ text: String) -> Bool {
        if item.title.localizedStandardContains(text) { return true }
        if case .lights(let group) = item {
            return group.rows.contains { $0.device.name.localizedStandardContains(text) }
        }
        return false
    }
}

extension RoomsTab {
    static func header(_ section: HomeRoom.Section) -> LocalizedStringKey {
        switch section {
        case .rooms: return "rooms.title"
        case .lights: return "rooms.section.lights"
        case .speakers: return "rooms.section.speakers"
        case .unassigned: return "rooms.section.unassigned"
        }
    }

    /// A configured type name is shown as written; the built-in kinds are localized.
    static func header(_ kind: HomeTypeGroup.Kind) -> Text {
        switch kind {
        case .named(let name): return Text(verbatim: name)
        case .lights: return Text("rooms.section.lights")
        case .speakers: return Text("rooms.section.speakers")
        case .other: return Text("rooms.types.other")
        }
    }

    static func title(_ grouping: RoomsGrouping) -> LocalizedStringKey {
        switch grouping {
        case .rooms: return "rooms.groupBy.rooms"
        case .types: return "rooms.groupBy.types"
        }
    }
}

/// One room card. The switch is a sibling of the NavigationLink, not inside
/// its label, so taps on it are not swallowed by the link.
struct RoomCard: View {
    @ObservedObject var context: HomeContext
    let room: HomeRoom
    let layout: HomeLayout

    var body: some View {
        ZStack(alignment: .topTrailing) {
            NavigationLink(value: room.id) { label }.buttonStyle(.plain)
            Toggle(room.displayName, isOn: binding)
                .labelsHidden()
                .padding(layout.gridSpacing)
                .disabled(!context.canSwitch(room) || context.isBusy(room))
        }
    }

    private var label: some View {
        let counts = context.counts(room.items)
        return VStack(alignment: .leading, spacing: layout.gridSpacing / 2) {
            Image(systemName: layout.icon(for: room)).font(.title2)
            Spacer(minLength: 0)
            Text(room.displayName).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
            Text(HomeText.onOf(counts.on, counts.total)).font(.caption).foregroundStyle(.secondary)
        }
        .padding(layout.gridSpacing)
        .frame(maxWidth: .infinity, minHeight: layout.tileMinHeight, alignment: .topLeading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: layout.cornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: layout.cornerRadius))
    }

    private var binding: Binding<Bool> {
        Binding(get: { context.isOn(room) },
                set: { value in Task { await context.setRoom(room, to: value) } })
    }
}

/// Room detail: the room's devices and light groups as tiles.
struct RoomDetailView: View {
    @ObservedObject var context: HomeContext
    let roomID: String
    let layout: HomeLayout
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ScrollView {
            if let room = context.room(id: roomID) {
                LazyVGrid(columns: layout.tileColumns(sizeClass), spacing: layout.gridSpacing) {
                    ForEach(room.items) { item in
                        ItemTile(context: context, item: item, layout: layout)
                    }
                }
                .padding(layout.gridSpacing)
                .navigationTitle(room.displayName)
            } else {
                ContentUnavailableView("rooms.gone", systemImage: layout.roomIcon)
            }
            ErrorLines(context: context)
        }
        .refreshable { await context.refresh(userInitiated: true) }
    }
}

/// The Tuya and Briturn error codes, each shown only when set.
struct ErrorLines: View {
    @ObservedObject var context: HomeContext

    var body: some View {
        VStack {
            if let code = context.tuya?.errorCode { Text(code) }
            if let code = context.briturn.errorCode { Text(code) }
        }
        .font(.footnote)
        .foregroundStyle(.red)
    }
}
