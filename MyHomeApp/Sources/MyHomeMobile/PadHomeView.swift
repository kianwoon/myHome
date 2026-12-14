import SwiftUI

extension HomeContext {
    /// The rooms in the Rooms tab's order: Tuya rooms, then speakers on their own, then devices in no
    /// room. Light groups no room claims are not rooms (see `unassignedGroups`).
    var orderedRooms: [HomeRoom] {
        let all = rooms
        return HomeRoom.Section.allCases.flatMap { section in all.filter { $0.section == section } }
    }
}

/// What the iPad Home shows inside its scroll view (docs/glow-mockup/iPadHome.dc.html): on the left
/// the greeting and summary, the scenes in a grid and a card per room with its devices; on the right
/// the "On now" card and the voice card. In a column narrower than the theme's `stackBelowWidth`
/// (an iPad held upright) the right-hand cards move above the sections, in one column.
/// Devices pinned as favourites, which the mockup has no place for, follow the rooms.
struct PadHomeContent: View {
    @ObservedObject var context: HomeContext
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    let layout: HomeLayout
    let onNewScene: () -> Void
    let onOpenVoice: () -> Void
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

    private var content: some View {
        Group {
            if stacked {
                VStack(alignment: .leading, spacing: m.sectionSpacing) {
                    header
                    aside
                    sections
                }
            } else {
                HStack(alignment: .top, spacing: m.columnSpacing) {
                    VStack(alignment: .leading, spacing: m.sectionSpacing) {
                        header
                        sections
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    aside.frame(width: m.asideWidth)
                }
            }
        }
        .padding(.top, m.topPadding)
        .padding(.horizontal, m.horizontalPadding)
        .padding(.bottom, m.bottomPadding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HomeHeader(devicesOn: context.onCount, roomsOn: context.rooms.filter { context.isOn($0) }.count,
                   onAccounts: {}, regular: true)
    }

    private var aside: some View {
        VStack(spacing: m.asideSpacing) {
            PadOnNowPanel(context: context, layout: layout)
            PadVoiceCard(onOpen: onOpenVoice)
        }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: m.sectionSpacing) {
            SceneStrip(scenes: scenes, runs: runs, onNewScene: onNewScene, grid: true)
            roomsSection
            favorites
            ErrorLines(context: context)
        }
    }

    private func title(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(GlowTheme.font(m.sectionTitleSize, .heavy))
            .foregroundStyle(Color.glow(.text))
            .accessibilityAddTraits(.isHeader)
    }

    /// The rooms that have something in them, two to a row; the cards of a row are as tall as its tallest.
    @ViewBuilder private var roomsSection: some View {
        let rooms = context.orderedRooms.filter { !$0.items.isEmpty }
        let pad = GlowTheme.metrics.pad.rooms
        let rows = stride(from: 0, to: rooms.count, by: pad.columns).map { Array(rooms[$0..<min($0 + pad.columns, rooms.count)]) }
        VStack(alignment: .leading, spacing: m.contentSpacing) {
            title("rooms.title")
            if rooms.isEmpty && context.unassignedGroups.isEmpty {
                Text("rooms.none")
                    .font(GlowTheme.font(GlowTheme.metrics.tile.stateSize, .regular))
                    .foregroundStyle(Color.glow(.textMuted))
            } else if !rooms.isEmpty {
                Grid(horizontalSpacing: pad.spacing, verticalSpacing: pad.spacing) {
                    ForEach(rows.indices, id: \.self) { index in
                        GridRow {
                            ForEach(rows[index]) { room in
                                PadRoomCard(context: context, room: room, layout: layout)
                            }
                            // A short last row keeps its cards one column wide.
                            ForEach(0..<(pad.columns - rows[index].count), id: \.self) { _ in
                                Color.clear.gridCellUnsizedAxes(.vertical)
                            }
                        }
                    }
                }
            }
            UnassignedLightsSection(context: context, layout: layout, titleSize: m.sectionTitleSize,
                                    spacing: m.contentSpacing)
        }
    }

    @ViewBuilder private var favorites: some View {
        if !context.favoriteItems.isEmpty {
            VStack(alignment: .leading, spacing: m.contentSpacing) {
                title("home.favorites")
                LazyVGrid(columns: layout.glowTileColumns(.regular), spacing: GlowTheme.metrics.tile.spacing) {
                    ForEach(context.favoriteItems) { item in
                        ItemTile(context: context, item: item, layout: layout)
                    }
                }
            }
        }
    }
}

