import SwiftUI

/// Rooms tab (Glow, docs/glow-mockup/Rooms.dc.html): the title, a search field, a Rooms | Types
/// control and a two-column grid of cards. A room card opens the room; a type card opens that
/// type's tiles. The search narrows the rooms by name and lists the devices and light groups whose
/// name (or one of whose lights' names) matches, wherever they live. Rooms are listed Tuya rooms
/// first, then speakers on their own, then devices in no room; light groups no room claims follow
/// as tiles under "Unassigned lights", with an offer to sort them into rooms.
struct RoomsTab: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    @State private var query = ""
    @State private var showAddSpeaker = false
    @State private var showNearby = false
    @AppStorage("roomsGrouping") private var grouping: RoomsGrouping = .rooms
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var screen: GlowTheme.Metrics.Screen { GlowTheme.metrics.screen }
    private var controls: GlowTheme.Metrics.Controls { GlowTheme.metrics.controls }
    private var compact: Bool { sizeClass != .regular }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: controls.titleSpacing) {
                    header
                    GlowSearchField(text: $query, prompt: "rooms.search")
                    if trimmedQuery.isEmpty {
                        GlowSegmented(options: RoomsGrouping.allCases, selection: $grouping,
                                      title: Self.title, label: "rooms.groupBy")
                    }
                    VStack(alignment: .leading, spacing: screen.sectionSpacing) { content }
                        .padding(.top, GlowTheme.metrics.rooms.gridTopSpacing)
                    if context.rooms.isEmpty && context.unassignedGroups.isEmpty { emptyState }
                    ErrorLines(context: context)
                }
                .padding(.horizontal, screen.sidePadding)
                .padding(.top, screen.headerTopPadding)
                .padding(.bottom, screen.sectionSpacing)
            }
            .glowScreen()
            // The Glow header (title + add button) on every width, so the iPad title keeps the
            // content's side padding instead of sitting against the sidebar.
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                RoomDetailView(context: context, roomID: id, layout: layout)
            }
            .navigationDestination(for: TypeRoute.self) { route in
                TypeDetailView(context: context, kind: route.kind, layout: layout)
            }
            .refreshable { await context.refresh(userInitiated: true) }
            .sheet(isPresented: $showAddSpeaker) { AddSpeakerView(context: context, layout: layout) }
            .sheet(isPresented: $showNearby) { NearbyBluetoothView(context: context) }
        }
        .fontDesign(.rounded)
    }

    /// The title and, where the navigation bar's button would be, the add menu.
    private var header: some View {
        HStack {
            GlowTitle(key: "tab.rooms")
            Spacer(minLength: 0)
            addMenu {
                GlowRoundLabel(symbol: "plus").accessibilityLabel(Text("rooms.add"))
            }
        }
    }

    private func addMenu<Face: View>(@ViewBuilder label: () -> Face) -> some View {
        Menu {
            Button { showAddSpeaker = true } label: { Label("speaker.add", systemImage: "hifispeaker") }
            Button { showNearby = true } label: {
                Label("nearby.title", systemImage: "antenna.radiowaves.left.and.right")
            }
        } label: { label() }
    }

    @ViewBuilder private var emptyState: some View {
        if context.tuya?.loading == true || context.briturn.loading {
            ProgressView().tint(Color.glow(.textMuted)).frame(maxWidth: .infinity)
        } else {
            Text("rooms.none")
                .font(GlowTheme.font(GlowTheme.metrics.tile.stateSize, .regular))
                .foregroundStyle(Color.glow(.textMuted))
        }
    }

    @ViewBuilder private var content: some View {
        if !trimmedQuery.isEmpty {
            searchResults(trimmedQuery)
        } else {
            switch grouping {
            case .rooms:
                SortLightsBanner(context: context)
                roomGrid(HomeRoom.Section.allCases.flatMap { section in context.rooms.filter { $0.section == section } })
                UnassignedLightsSection(context: context, layout: layout, titleSize: screen.sectionTitleSize,
                                        spacing: GlowTheme.metrics.rooms.spacing)
            case .types: typeGrid
            }
        }
    }

    /// One card per type; a card opens that type's tiles.
    private var typeGrid: some View {
        let groups = HomeTypeGroup.build(context.allItems, types: layout.categoryTypes ?? [:])
        return LazyVGrid(columns: cardColumns, spacing: GlowTheme.metrics.rooms.spacing) {
            ForEach(groups) { group in
                NavigationLink(value: TypeRoute(kind: group.kind)) {
                    RoomCardLook(name: Self.header(group.kind), dots: context.deviceDots(group.items, layout: layout),
                                 contents: context.contentsText(group.items, layout: layout,
                                                                maxTypes: GlowTheme.metrics.rooms.contentsMaxTypes))
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func searchResults(_ text: String) -> some View {
        let rooms = context.rooms.filter { $0.displayName.localizedStandardContains(text) }
        let items = context.allItems.filter { Self.matches($0, text) }
        if !rooms.isEmpty {
            sectionTitle("rooms.title")
            roomGrid(rooms)
        }
        if !items.isEmpty {
            sectionTitle("rooms.search.devices")
            tileGrid(items)
        }
        if rooms.isEmpty && items.isEmpty {
            ContentUnavailableView.search(text: text)
        }
    }

    private func sectionTitle(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(GlowTheme.font(screen.sectionTitleSize, .heavy))
            .foregroundStyle(Color.glow(.text))
            .accessibilityAddTraits(.isHeader)
    }

    /// Two flexible columns on the iPhone; the layout's adaptive columns on the iPad.
    private var cardColumns: [GridItem] {
        let spacing = GlowTheme.metrics.rooms.spacing
        if compact { return Array(repeating: GridItem(.flexible(), spacing: spacing), count: layout.roomGridColumns) }
        return layout.roomColumns(sizeClass)
    }

    private func roomGrid(_ rooms: [HomeRoom]) -> some View {
        LazyVGrid(columns: cardColumns, spacing: GlowTheme.metrics.rooms.spacing) {
            ForEach(rooms) { room in
                RoomCard(context: context, room: room, layout: layout)
            }
        }
    }

    private func tileGrid(_ items: [HomeItem]) -> some View {
        LazyVGrid(columns: layout.glowTileColumns(sizeClass), spacing: GlowTheme.metrics.tile.spacing) {
            ForEach(items) { item in
                ItemTile(context: context, item: item, layout: layout)
            }
        }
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

extension HomeLayout {
    /// Columns of a tile grid in the Glow screens: the theme's fixed count on the iPhone, the
    /// layout's adaptive columns on the iPad.
    func glowTileColumns(_ sizeClass: UserInterfaceSizeClass?) -> [GridItem] {
        let tile = GlowTheme.metrics.tile
        if sizeClass != .regular {
            return Array(repeating: GridItem(.flexible(), spacing: tile.spacing), count: tile.columns)
        }
        return tileColumns(sizeClass)
    }
}

/// What a type card pushes: the tiles of that type.
struct TypeRoute: Hashable {
    let kind: HomeTypeGroup.Kind
}

/// One room card. A tap opens the room. The room has no switch on its face; turning everything in
/// it on or off is in the card's long-press menu and its accessibility actions.
struct RoomCard: View {
    @ObservedObject var context: HomeContext
    let room: HomeRoom
    let layout: HomeLayout

    var body: some View {
        NavigationLink(value: room.id) {
            RoomCardLook(name: Text(verbatim: room.displayName), dots: context.deviceDots(room.items, layout: layout),
                         contents: context.contentsText(room.items, layout: layout,
                                                        maxTypes: GlowTheme.metrics.rooms.contentsMaxTypes))
        }
        .buttonStyle(.plain)
        .contextMenu { if context.canSwitch(room) { switchButton } }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text(switchTitle)) { toggle() }
    }

    private var switchButton: some View {
        Button { toggle() } label: {
            Label(switchTitle, systemImage: "power")
        }
        .disabled(context.isBusy(room))
    }

    private var switchTitle: LocalizedStringKey { context.isOn(room) ? "rooms.turnOff" : "rooms.turnOn" }

    private func toggle() {
        guard context.canSwitch(room), !context.isBusy(room) else { return }
        let value = !context.isOn(room)
        Task { await context.setRoom(room, to: value) }
    }
}

/// Room detail: the room's devices and light groups as tiles.
struct RoomDetailView: View {
    @ObservedObject var context: HomeContext
    let roomID: String
    let layout: HomeLayout

    var body: some View {
        if let room = context.room(id: roomID) {
            TileGridPage(context: context, items: room.items, layout: layout) { Text(verbatim: room.displayName) }
        } else {
            ContentUnavailableView("rooms.gone", systemImage: layout.roomIcon).glowScreen()
        }
    }
}

/// Type detail: the tiles of one type.
struct TypeDetailView: View {
    @ObservedObject var context: HomeContext
    let kind: HomeTypeGroup.Kind
    let layout: HomeLayout

    var body: some View {
        let group = HomeTypeGroup.build(context.allItems, types: layout.categoryTypes ?? [:]).first { $0.kind == kind }
        TileGridPage(context: context, items: group?.items ?? [], layout: layout) { RoomsTab.header(kind) }
    }
}

/// A pushed page of device tiles under a navigation title, on the Glow background.
private struct TileGridPage: View {
    @ObservedObject var context: HomeContext
    let items: [HomeItem]
    let layout: HomeLayout
    let title: () -> Text
    @Environment(\.horizontalSizeClass) private var sizeClass

    init(context: HomeContext, items: [HomeItem], layout: HomeLayout, title: @escaping () -> Text) {
        self.context = context
        self.items = items
        self.layout = layout
        self.title = title
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: layout.glowTileColumns(sizeClass), spacing: GlowTheme.metrics.tile.spacing) {
                ForEach(items) { item in
                    ItemTile(context: context, item: item, layout: layout)
                }
            }
            .padding(.horizontal, GlowTheme.metrics.screen.sidePadding)
            .padding(.vertical, GlowTheme.metrics.screen.contentSpacing)
            ErrorLines(context: context).padding(.horizontal, GlowTheme.metrics.screen.sidePadding)
        }
        .glowScreen()
        .navigationTitle(title())
        .toolbar(.visible, for: .navigationBar)
        .refreshable { await context.refresh(userInitiated: true) }
        .fontDesign(.rounded)
    }
}

/// The Tuya and Briturn error codes, each shown only when set, in the status colour.
struct ErrorLines: View {
    @ObservedObject var context: HomeContext

    var body: some View {
        VStack {
            if let code = context.tuya?.errorCode { Text(code) }
            if let code = context.briturn.errorCode { Text(code) }
        }
        .font(GlowTheme.font(GlowTheme.metrics.tile.stateSize, .regular))
        .foregroundStyle(Color.glow(.dangerText))
    }
}
