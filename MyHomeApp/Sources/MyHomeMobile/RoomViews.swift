import SwiftUI

/// Rooms tab (docs/ios27-option-a/RoomsOptionA.dc.html) on the wallpaper: a glass add button, the
/// title, a glass search field, a Rooms | Types glass control and a two-column grid of glass cards.
/// A room card opens the room; a type card opens that type's tiles. The search narrows the rooms by name and lists the devices and light groups whose
/// name (or one of whose lights' names) matches, wherever they live. Rooms are listed Tuya rooms
/// first, then speakers on their own, then devices in no room; light groups no room claims follow
/// as tiles under "Unassigned lights", with an offer to sort them into rooms.
struct RoomsTab: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    /// The tab's navigation stack, owned by the caller so the iPad sidebar's room rows can open a room.
    @Binding var path: NavigationPath
    /// The id of the room whose screen is open in this tab (nil on the list), for the iPad sidebar's highlight.
    @Binding var openRoom: String?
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
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: controls.titleSpacing) {
                    header
                    GlowSearchField(text: $query, prompt: "rooms.search")
                    if trimmedQuery.isEmpty {
                        GlowSegmented(options: RoomsGrouping.allCases, selection: $grouping,
                                      title: Self.title, label: "rooms.groupBy", glass: true)
                    }
                    VStack(alignment: .leading, spacing: screen.sectionSpacing) { content }
                        .padding(.top, GlowTheme.metrics.rooms.gridTopSpacing)
                    if context.rooms.isEmpty && context.unassignedGroups.isEmpty { NoRoomsView(context: context) }
                    ErrorLines(context: context)
                }
                .padding(.horizontal, screen.sidePadding)
                .padding(.top, compact ? GlowTheme.metrics.phone.capsuleTopPadding : screen.headerTopPadding)
                .padding(.bottom, screen.sectionSpacing)
            }
            .glowScreen()
            // The Glow header (title + add button) on every width, so the iPad title keeps the
            // content's side padding instead of sitting against the sidebar.
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                // `task(id:)`, not `onAppear`: when the sidebar swaps one room for another, SwiftUI
                // keeps the same destination view, so `onAppear` would not run again.
                RoomDetailView(context: context, roomID: id, layout: layout)
                    .task(id: id) { openRoom = id }
            }
            // Back on the list: no room is open. A device page pushed over a room keeps its room.
            .onChange(of: path.count) { if path.isEmpty { openRoom = nil } }
            .navigationDestination(for: TypeRoute.self) { route in
                TypeDetailView(context: context, kind: route.kind, layout: layout)
            }
            .refreshable { await context.refresh(userInitiated: true) }
            .sheet(isPresented: $showAddSpeaker) { AddSpeakerView(context: context, layout: layout) }
            .sheet(isPresented: $showNearby) { NearbyBluetoothView(context: context) }
        }
        .fontDesign(GlowTheme.fontDesign)
    }

    /// The add menu and the title: on the iPhone the button sits above the title at the right (the
    /// board); on the iPad both share a line.
    @ViewBuilder private var header: some View {
        let add = addMenu {
            GlowRoundLabel(symbol: "plus", glass: true).accessibilityLabel(Text("rooms.add"))
        }
        if compact {
            HStack {
                Spacer(minLength: 0)
                add
            }
            GlowTitle(key: "tab.rooms").padding(.top, -controls.titleOverlap)
        } else {
            HStack {
                GlowTitle(key: "tab.rooms")
                Spacer(minLength: 0)
                add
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
        return cardGrid(groups) { group in
            NavigationLink(value: TypeRoute(kind: group.kind)) {
                RoomCardLook(name: Self.header(group.kind), status: context.roomStatus(group.items, layout: layout),
                             contents: context.contentsText(group.items, layout: layout,
                                                            maxTypes: GlowTheme.metrics.rooms.contentsMaxTypes),
                             isTypeCard: true)
            }
            .buttonStyle(.plain)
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
            // A system placeholder drawn on the wallpaper: dark scheme, so its text is light in both appearances.
            ContentUnavailableView.search(text: text).environment(\.colorScheme, .dark)
        }
    }

    private func sectionTitle(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(GlowTheme.font(screen.sectionTitleSize, .bold))
            .wallpaperText()
            .accessibilityAddTraits(.isHeader)
    }

    /// Equal-height cards in `layout.roomGridColumns` columns on the iPhone; the layout's adaptive
    /// columns on the iPad.
    private func cardGrid<Item: Identifiable, Card: View>(_ items: [Item], @ViewBuilder card: @escaping (Item) -> Card) -> some View {
        EqualHeightGrid(items: items, columns: layout.roomGridColumns, spacing: GlowTheme.metrics.rooms.spacing,
                        adaptive: compact ? nil : layout.roomColumns(sizeClass), cell: card)
    }

    private func roomGrid(_ rooms: [HomeRoom]) -> some View {
        cardGrid(rooms) { room in RoomCard(context: context, room: room, layout: layout) }
    }

    private func tileGrid(_ items: [HomeItem]) -> some View {
        GlassEffectContainer {
            EqualHeightGrid(items: items, layout: layout, sizeClass: sizeClass) { item in
                ItemTile(context: context, item: item, layout: layout)
            }
        }
    }

    /// An item matches on its own title; a light group also on any light's name.
    static func matches(_ item: HomeItem, _ text: String) -> Bool {
        if item.title.localizedStandardContains(text) { return true }
        if case .lights(let group) = item {
            return group.rows.contains { $0.displayName.localizedStandardContains(text) || $0.device.name.localizedStandardContains(text) }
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
    @State private var confirmOff = false

    var body: some View {
        NavigationLink(value: room.id) {
            RoomCardLook(name: Text(verbatim: room.displayName), status: context.roomStatus(room.items, layout: layout),
                         contents: context.contentsText(room.items, layout: layout,
                                                        maxTypes: GlowTheme.metrics.rooms.contentsMaxTypes))
        }
        .buttonStyle(.plain)
        .contextMenu { if context.canSwitch(room) { switchButton } }
        .roomOffDialog(context: context, room: room, isPresented: $confirmOff)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text(switchTitle)) { toggle() }
    }

    private var switchButton: some View {
        Button { toggle() } label: {
            Label(switchTitle, systemImage: "power")
        }
        .disabled(context.isBusy(room))
    }

    private var switchTitle: LocalizedStringKey { context.offersOff(room) ? "rooms.turnOff" : "rooms.turnOn" }

    /// Turning off asks first; turning on goes straight through.
    private func toggle() {
        if context.offersOff(room) { confirmOff = true } else { context.switchRoom(room) }
    }
}

extension View {
    /// "Turn off everything in <room>?", with the Keep-on devices that stay on named in the message.
    /// Confirming only ever turns off, so a state change behind the dialog cannot flip it to "on".
    func roomOffDialog(context: HomeContext, room: HomeRoom, isPresented: Binding<Bool>) -> some View {
        confirmationDialog("room.turnOff.confirm \(room.displayName)", isPresented: isPresented, titleVisibility: .visible) {
            Button("room.turnOff", role: .destructive) { context.turnRoomOff(room) }
            Button("common.cancel", role: .cancel) {}
        } message: {
            if let staying = context.stayingOnText(room.items) { Text(staying) }
        }
    }
}

/// Room screen (docs/ios27-option-a/StudyRoomOptionA.dc.html): a glass back button, a glass "Turn
/// Room Off" capsule when the room can be switched, the name, "4 on, 3 offline" and the tiles.
struct RoomDetailView: View {
    @ObservedObject var context: HomeContext
    let roomID: String
    let layout: HomeLayout
    @State private var confirmOff = false

    var body: some View {
        if let room = context.room(id: roomID) {
            TileGridPage(context: context, items: context.quietLast(room.items), layout: layout, title: Text(verbatim: room.displayName)) {
                if context.canSwitch(room) { switchCapsule(room) }
            } slot: {
                LitBrightnessBar(context: context, roomID: roomID, layout: layout)
            }
        } else {
            // The system bar stays here (no custom back button).
            ContentUnavailableView("rooms.gone", systemImage: layout.roomIcon)
                .environment(\.colorScheme, .dark)
                .glowScreen()
        }
    }

    /// The glass capsule that turns everything in the room off (on, when nothing is).
    private func switchCapsule(_ room: HomeRoom) -> some View {
        let detail = GlowTheme.metrics.detail
        let busy = context.isBusy(room)
        let offersOff = context.offersOff(room)
        let title: LocalizedStringKey = offersOff ? "room.turnOff" : "room.turnOn"
        return Button { if offersOff { confirmOff = true } else { context.switchRoom(room) } } label: {
            HStack(spacing: detail.capsuleSpacing) {
                if let icon = layout.offIcon {
                    Image(systemName: icon).font(GlowTheme.font(detail.capsuleGlyphSize, .semibold))
                }
                Text(title).font(GlowTheme.font(detail.capsuleTextSize, .semibold))
            }
            .foregroundStyle(.primary)
            .opacity(busy ? GlowTheme.metrics.controls.disabledOpacity : 1)
            .padding(.horizontal, detail.capsuleHorizontalPadding)
            .glowMinHeight(detail.capsuleHeight)
            .glowGlass(in: Capsule(), interactive: !busy)
        }
        .buttonStyle(GlassLabelButtonStyle())
        .disabled(busy)
        .roomOffDialog(context: context, room: room, isPresented: $confirmOff)
    }
}

/// Type detail: the tiles of one type.
struct TypeDetailView: View {
    @ObservedObject var context: HomeContext
    let kind: HomeTypeGroup.Kind
    let layout: HomeLayout

    var body: some View {
        let group = HomeTypeGroup.build(context.allItems, types: layout.categoryTypes ?? [:]).first { $0.kind == kind }
        TileGridPage(context: context, items: context.quietLast(group?.items ?? []), layout: layout, title: RoomsTab.header(kind)) {
            EmptyView()
        } slot: {
            EmptyView()
        }
    }
}

/// A pushed screen of device tiles on the wallpaper (a room, a type): a glass back button instead of
/// the system bar (the edge swipe still goes back, `NavigationSwipeBack`), an optional trailing
/// control, the large title with its summary line, an optional control for all of them, and the tiles.
private struct TileGridPage<Trailing: View, Slot: View>: View {
    @ObservedObject var context: HomeContext
    let items: [HomeItem]
    let layout: HomeLayout
    let title: Text
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let slot: () -> Slot
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var detail: GlowTheme.Metrics.Detail { GlowTheme.metrics.detail }
    private var phone: GlowTheme.Metrics.Phone { GlowTheme.metrics.phone }
    private var screen: GlowTheme.Metrics.Screen { GlowTheme.metrics.screen }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: detail.spacing) {
                HStack {
                    Spacer(minLength: 0)
                    trailing()
                }
                titleBlock
                slot()
                GlassEffectContainer {
                    EqualHeightGrid(items: items, layout: layout, sizeClass: sizeClass) { item in
                        ItemTile(context: context, item: item, layout: layout, dimsQuiet: true)
                    }
                }
                ErrorLines(context: context)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, screen.sidePadding)
            .padding(.top, phone.capsuleTopPadding)
            .padding(.bottom, screen.sectionSpacing)
        }
        .glowScreen()
        // The system back button (Liquid Glass, swipe-back, and placed clear of iPadOS window
        // controls by the system); the page draws its own title, so the bar shows no title or fill.
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await context.refresh(userInitiated: true) }
        .fontDesign(GlowTheme.fontDesign)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: phone.summarySpacing) {
            title
                .font(GlowTheme.font(phone.titleSize, .bold))
                .wallpaperText()
                .accessibilityAddTraits(.isHeader)
            Text(context.summaryText(items, layout: layout))
                .font(GlowTheme.font(phone.summarySize, .medium))
                .wallpaperText(phone.summaryOpacity)
        }
        .padding(.top, -detail.titleOverlap)
    }
}

/// Stands where the rooms would be when there are none to show. "No rooms" is only said when the
/// accounts answered: before that it is a spinner, and after a failure `ErrorLines` gives the reason.
struct NoRoomsView: View {
    @ObservedObject var context: HomeContext

    var body: some View {
        switch context.roomListing {
        case .pending:
            ProgressView().tint(Color.glow(.paper)).frame(maxWidth: .infinity)
        case .failed:
            EmptyView()
        case .answered:
            Text("rooms.none")
                .font(GlowTheme.font(GlowTheme.metrics.tile.stateSize, .regular))
                .wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
        }
    }
}

/// The Tuya and Briturn error codes, each shown only when set, in the status colour. An unreachable
/// Tuya cloud is said in words, once a retry has missed too.
struct ErrorLines: View {
    @ObservedObject var context: HomeContext

    var body: some View {
        VStack {
            if context.tuya?.reach.isOut == true { Text("home.cloud.unreachable") }
            if let code = context.tuya?.errorCode { Text(code) }
            if let code = context.briturn.errorCode { Text(code) }
        }
        .font(GlowTheme.font(GlowTheme.metrics.tile.stateSize, .regular))
        .foregroundStyle(Color.glow(.dangerText))
    }
}
