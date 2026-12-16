import SwiftUI

extension HomeContext {
    /// The rooms in the Rooms tab's order: Tuya rooms, then speakers on their own, then devices in no
    /// room. Light groups no room claims are not rooms (see `unassignedGroups`).
    var orderedRooms: [HomeRoom] {
        let all = rooms
        return HomeRoom.Section.allCases.flatMap { section in all.filter { $0.section == section } }
    }
}

/// What the iPad Home shows inside its scroll view (docs/ios27-option-a/iPadHomeOptionA.dc.html):
/// the title and summary with a glass + button; on the left "On Now" (the rooms as labels over grids
/// of the tiles that are on), on the right the "Hold to talk" card and the scenes as cards; below,
/// full width, the room cards in a grid. In a column narrower than the theme's `stackBelowWidth` (an
/// iPad held upright) the right-hand cards move above the sections, in one column. Devices pinned
/// as favourites, which the board has no place for, follow the rooms.
struct PadHomeContent: View {
    @ObservedObject var context: HomeContext
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    let layout: HomeLayout
    let onNewScene: () -> Void
    let onOpenVoice: () -> Void
    /// The shared voice model; nil without voice settings, which leaves the card out.
    var voice: VoiceModel?
    /// The My Room button's model; nil without a Bluetooth route (no button).
    var myRoom: MyRoomModel?
    var onMyRoom: () -> Void = {}
    /// The width of the column this is in, measured; 0 until the first layout.
    @State private var width: Double = 0

    private var m: GlowTheme.Metrics.Pad.Home { GlowTheme.metrics.pad.home }
    private var stacked: Bool { width > 0 && width < m.stackBelowWidth }

    var body: some View {
        // Measure the width the column offers, not the content's own size: content that overflows
        // a too-narrow column would otherwise read as wide and never stack.
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .zero)
                .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { width = $0 }
            content
        }
    }

    private var onNow: some View {
        OnNowSection(context: context, layout: layout, columns: m.onNowColumns, titleSize: m.sectionTitleSize)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: m.sectionSpacing) {
            header
            if stacked {
                aside
                onNow
            } else {
                HStack(alignment: .top, spacing: m.columnSpacing) {
                    onNow.frame(maxWidth: .infinity, alignment: .topLeading)
                    aside.frame(width: m.asideWidth)
                }
            }
            roomsSection
            favorites
            ErrorLines(context: context)
        }
        .padding(.top, m.topPadding)
        .padding(.horizontal, m.horizontalPadding)
        .padding(.bottom, m.bottomPadding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// The title block and the glass + that adds a scene.
    private var header: some View {
        VStack(alignment: .leading, spacing: m.sectionSpacing) {
            HStack(alignment: .top) {
                HomeHeader(devicesOn: context.onCount, roomsOn: context.rooms.filter { context.isOn($0) }.count)
                Spacer(minLength: 0)
                if let myRoom { MyRoomButton(model: myRoom, action: onMyRoom) }
                GlowRoundButton(symbol: GlowTheme.metrics.scene.newIcon, label: "scenes.new", glass: true, action: onNewScene)
            }
            if let myRoom { MyRoomNotice(model: myRoom) }
        }
    }

    /// The voice card over the scenes.
    private var aside: some View {
        VStack(alignment: .leading, spacing: m.sectionSpacing) {
            if let voice { PadVoiceCard(model: voice, onOpen: onOpenVoice) }
            scenesSection
        }
    }

    private func title(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(GlowTheme.font(m.sectionTitleSize, .bold))
            .wallpaperText()
            .accessibilityAddTraits(.isHeader)
    }

    /// "Scenes": a card per scene (a tap on the card only runs / stops it here; editing is in the
    /// Scenes section), and the last run's outcome under them.
    private var scenesSection: some View {
        VStack(alignment: .leading, spacing: m.contentSpacing) {
            title("scenes.title")
            if scenes.scenes.isEmpty {
                Text("scenes.empty.hint")
                    .font(GlowTheme.font(GlowTheme.metrics.tile.stateSize, .regular))
                    .wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
            } else {
                GlassEffectContainer {
                    VStack(spacing: GlowTheme.metrics.sceneCard.spacing) {
                        ForEach(scenes.scenes) { scene in SceneCard(scene: scene, runs: runs) }
                    }
                }
            }
            SceneWaitingText(runs: runs)
                .wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
            if let result = runs.result {
                Text(result.spokenText)
                    .font(.caption)
                    .wallpaperText(result.allSent ? GlowTheme.metrics.glass.subtextOpacity : 1)
            }
        }
    }

    /// The rooms that have something in them, as the Rooms tab's glass cards in equal-height rows.
    @ViewBuilder private var roomsSection: some View {
        let rooms = context.orderedRooms.filter { !$0.items.isEmpty }
        VStack(alignment: .leading, spacing: m.contentSpacing) {
            title("rooms.title")
            if rooms.isEmpty && context.unassignedGroups.isEmpty {
                Text("rooms.none")
                    .font(GlowTheme.font(GlowTheme.metrics.tile.stateSize, .regular))
                    .wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
            } else if !rooms.isEmpty {
                EqualHeightGrid(items: rooms, columns: m.roomColumns, spacing: GlowTheme.metrics.rooms.spacing) { room in
                    RoomCard(context: context, room: room, layout: layout)
                }
            }
            UnassignedLightsSection(context: context, layout: layout, titleSize: m.sectionTitleSize,
                                    spacing: m.contentSpacing)
        }
    }

    @ViewBuilder private var favorites: some View {
        if !context.homeFavoriteItems.isEmpty {
            VStack(alignment: .leading, spacing: m.contentSpacing) {
                title("home.favorites")
                GlassEffectContainer {
                    LazyVGrid(columns: layout.glowTileColumns(.regular), spacing: GlowTheme.metrics.tile.spacing) {
                        ForEach(context.homeFavoriteItems) { item in
                            ItemTile(context: context, item: item, layout: layout)
                        }
                    }
                }
            }
        }
    }
}
