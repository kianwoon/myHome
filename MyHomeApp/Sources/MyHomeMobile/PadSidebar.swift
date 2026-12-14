import SwiftUI

/// The iPad's sidebar (docs/glow-mockup/iPadHome.dc.html): the app's name with its mark, a row per
/// section (the chosen one in a light pill), a scrolling list of the home's rooms with how many
/// things are on in each, and the Accounts button at the bottom. It is a fixed column, not the
/// system sidebar. A room row opens the Rooms section, as the mockup's rows do.
struct PadSidebar: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    @Binding var selection: MainSection
    let onAccounts: () -> Void

    private var m: GlowTheme.Metrics.Pad.Sidebar { GlowTheme.metrics.pad.sidebar }

    var body: some View {
        VStack(alignment: .leading, spacing: m.spacing) {
            brand
            nav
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
        .background { Color.glow(.sidebar).ignoresSafeArea() }
        .overlay(alignment: .trailing) {
            Color.glow(.sidebarBorder).frame(width: m.borderWidth).ignoresSafeArea()
        }
    }

    private var brand: some View {
        HStack(spacing: m.brandSpacing) {
            Image(systemName: MainSection.home.symbol)
                .font(.system(size: m.brandGlyph, weight: .heavy))
                .foregroundStyle(Color.glow(.onText))
                .frame(width: m.brandTile, height: m.brandTile)
                .background(Color.glow(.onFill), in: RoundedRectangle(cornerRadius: m.brandRadius))
                .accessibilityHidden(true)
            Text(verbatim: HomeHeader.appName)
                .font(GlowTheme.font(m.brandSize, .heavy))
                .foregroundStyle(Color.glow(.text))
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
                            .font(.system(size: m.rowGlyph, weight: chosen ? .heavy : .semibold))
                            .frame(width: m.rowGlyph)
                        Text(item.title)
                            .font(GlowTheme.font(m.rowSize, chosen ? .heavy : .bold))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Color.glow(chosen ? .paper : .textSecondary))
                    .padding(.horizontal, m.rowHorizontalPadding)
                    .frame(height: m.rowHeight)
                    .background(Color.glow(.paper).opacity(chosen ? m.selectedOpacity : 0),
                                in: RoundedRectangle(cornerRadius: m.rowRadius))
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
            .foregroundStyle(Color.glow(.textDim))
            .padding(.top, m.roomsTopSpacing)
            .padding(.horizontal, m.roomsHorizontalPadding)
            .padding(.bottom, m.roomsBottomSpacing)
            .accessibilityAddTraits(.isHeader)
    }

    private func roomRow(_ room: HomeRoom) -> some View {
        let dots = context.deviceDots(room.items, layout: layout)
        return Button { selection = .rooms } label: {
            HStack(spacing: m.rowSpacing) {
                dot(dots)
                Text(verbatim: room.displayName)
                    .font(GlowTheme.font(m.roomNameSize, .semibold))
                    .foregroundStyle(Color.glow(.controlGlyph))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if dots.on > 0 {
                    Text("\(dots.on)")
                        .font(GlowTheme.font(m.roomCountSize, .regular))
                        .foregroundStyle(Color.glow(.textDim))
                }
            }
            .padding(.horizontal, m.rowHorizontalPadding)
            .frame(height: m.roomHeight)
            .contentShape(RoundedRectangle(cornerRadius: m.roomRadius))
        }
        .buttonStyle(.plain)
    }

    /// A lit light's colour with a glow, the neutral on colour for something else that is on, else dim.
    @ViewBuilder private func dot(_ dots: DeviceDots) -> some View {
        Group {
            if let colour = dots.halo?.swiftUI {
                Circle().fill(colour).shadow(color: colour, radius: GlowTheme.radius(forBlur: m.roomDotGlowBlur))
            } else {
                Circle().fill(Color.glow(dots.on > 0 ? .onFill : .segmentOff))
            }
        }
        .frame(width: m.roomDot, height: m.roomDot)
        .accessibilityHidden(true)
    }

    private var accounts: some View {
        Button(action: onAccounts) {
            HStack(spacing: m.accountsSpacing) {
                Image(systemName: "person")
                    .font(.system(size: m.accountsGlyph, weight: .semibold))
                    .foregroundStyle(Color.glow(.controlGlyph))
                    .frame(width: m.accountsAvatar, height: m.accountsAvatar)
                    .background(Color.glow(.control), in: Circle())
                    .accessibilityHidden(true)
                Text("home.accounts")
                    .font(GlowTheme.font(m.accountsSize, .bold))
                    .foregroundStyle(Color.glow(.text))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, m.accountsPadding)
            .frame(height: m.accountsHeight)
            .background(Color.glow(.panel), in: RoundedRectangle(cornerRadius: m.accountsRadius))
            .contentShape(RoundedRectangle(cornerRadius: m.accountsRadius))
        }
        .buttonStyle(.plain)
    }
}
