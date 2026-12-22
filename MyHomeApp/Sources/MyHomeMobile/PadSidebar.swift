import SwiftUI

/// The iPad's sidebar (docs/ios27-option-a/iPadHomeOptionA.dc.html): a glass column with the app's name
/// and mark, a row per section (the chosen one on the system fill), a scrolling list of the home's
/// rooms with how many things are on in each, and the Accounts button at the bottom. It is a fixed
/// column, not the system sidebar. A room row opens that room's screen in the Rooms section.
struct PadSidebar: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    @Binding var selection: MainSection
    let onAccounts: () -> Void
    /// The room whose screen is showing, drawn in the same light pill as the chosen section.
    let openRoomID: String?
    /// Opens the room with this id.
    let onRoom: (String) -> Void
    /// The My Room row's model and what its tap does; nil model = no row.
    var myRoom: MyRoomModel?
    var onMyRoom: () -> Void = {}

    private var m: GlowTheme.Metrics.Pad.Sidebar { GlowTheme.metrics.pad.sidebar }

    var body: some View {
        // Glass over the window's wallpaper, edge to edge, as iPadOS 27 draws its own sidebars (seen in
        // Settings); the mockup's floating panel is the iPadOS 26 look. The glass is the column's own,
        // grown over the safe areas, not a background: on a glass background the system fill behind the
        // chosen row does not show and the grey words wash out.
        GeometryReader { window in
            column
                .padding(window.safeAreaInsets)
                .glowGlass(in: Rectangle())
                .ignoresSafeArea()
        }
        .frame(width: m.width)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: m.spacing) {
            brand
            nav
            if let myRoom { MyRoomSidebarRow(model: myRoom, action: onMyRoom) }
            roomsTitle
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(context.orderedRooms) { room in roomRow(room) }
                }
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: .infinity)
            accounts
        }
        .padding(.top, m.topPadding)
        .padding(.horizontal, m.horizontalPadding)
        .padding(.bottom, m.bottomPadding)
        .frame(width: m.width)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var subtext: Color { .glassSubtext }

    /// The chosen section's symbol: the accent the tab bar uses for its selected item.
    private var selectedTint: Color { GlowTheme.systemColour(named: GlowTheme.metrics.tabBar.accentName) ?? .accentColor }

    private var brand: some View {
        HStack(spacing: m.brandSpacing) {
            Image(systemName: MainSection.home.symbol)
                .font(GlowTheme.font(m.brandGlyph, .heavy))
                .foregroundStyle(Color.glow(.onText))
                .glowSquare(m.brandTile)
                .background(Color.glow(.onFill), in: RoundedRectangle(cornerRadius: m.brandRadius))
                .accessibilityHidden(true)
            Text(verbatim: HomeHeader.appName)
                .font(GlowTheme.font(m.brandSize, .heavy))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, m.brandHorizontalPadding)
        .padding(.bottom, m.brandBottomPadding)
    }

    private var nav: some View {
        VStack(spacing: m.navSpacing) {
            ForEach(MainSection.allCases) { item in
                let chosen = selection == item
                Button { selection = item } label: {
                    HStack(spacing: m.rowSpacing) {
                        Image(systemName: item.symbol)
                            .font(GlowTheme.font(m.rowGlyph, chosen ? .heavy : .semibold))
                            .glowSquare(m.rowGlyph)
                            .foregroundStyle(chosen ? selectedTint : Color.primary)
                        Text(item.title)
                            .font(GlowTheme.font(m.rowSize, chosen ? .heavy : .bold))
                        Spacer(minLength: 0)
                    }
                    // The words stay `.primary` when chosen, as in the system's sidebars: the accent is
                    // hard to read on clear glass over a photo.
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, m.rowHorizontalPadding)
                    .glowMinHeight(m.rowHeight)
                    .glowGlassFill(in: RoundedRectangle(cornerRadius: m.rowRadius), active: chosen)
                    .contentShape(RoundedRectangle(cornerRadius: m.rowRadius))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
    }

    private var roomsTitle: some View {
        Text("tab.rooms")
            .font(GlowTheme.font(m.roomsTitleSize, .heavy))
            .tracking(m.roomsTitleSize * m.roomsTitleTracking)
            .textCase(.uppercase)
            .foregroundStyle(subtext)
            .padding(.top, m.roomsTopSpacing)
            .padding(.horizontal, m.roomsHorizontalPadding)
            .padding(.bottom, m.roomsBottomSpacing)
            .accessibilityAddTraits(.isHeader)
    }

    private func roomRow(_ room: HomeRoom) -> some View {
        let dots = context.deviceDots(room.items, layout: layout)
        let open = openRoomID == room.id
        return Button { onRoom(room.id) } label: {
            HStack(spacing: m.rowSpacing) {
                dot(dots)
                Text(verbatim: room.displayName)
                    .font(GlowTheme.font(m.roomNameSize, open ? .heavy : .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if dots.on > 0 {
                    Text("\(dots.on)")
                        .font(GlowTheme.font(m.roomCountSize, .regular))
                        .foregroundStyle(subtext)
                }
            }
            .padding(.horizontal, m.rowHorizontalPadding)
            .glowMinHeight(m.roomHeight)
            .glowGlassFill(in: RoundedRectangle(cornerRadius: m.roomRadius), active: open)
            .contentShape(RoundedRectangle(cornerRadius: m.roomRadius))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(open ? .isSelected : [])
    }

    /// A lit light's colour with a glow, the neutral on colour for something else that is on, else dim.
    @ViewBuilder private func dot(_ dots: DeviceDots) -> some View {
        Group {
            if let colour = dots.halo?.swiftUI {
                Circle().fill(colour).shadow(color: colour, radius: GlowTheme.radius(forBlur: m.roomDotGlowBlur))
            } else {
                Circle().fill(Color.primary.opacity(dots.on > 0 ? GlowTheme.metrics.tile.onFillOpacity : m.idleDotOpacity))
            }
        }
        .glowSquare(m.roomDot)
        .accessibilityHidden(true)
    }

    private var accounts: some View {
        Button(action: onAccounts) {
            HStack(spacing: m.accountsSpacing) {
                Image(systemName: "person")
                    .font(GlowTheme.font(m.accountsGlyph, .semibold))
                    .foregroundStyle(.primary)
                    .glowSquare(m.accountsAvatar)
                    .accessibilityHidden(true)
                Text("home.accounts")
                    .font(GlowTheme.font(m.accountsSize, .bold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, m.accountsPadding)
            .glowMinHeight(m.accountsHeight)
            .glowGlassFill(in: RoundedRectangle(cornerRadius: m.accountsRadius))
            .contentShape(RoundedRectangle(cornerRadius: m.accountsRadius))
        }
        .buttonStyle(.plain)
    }
}
