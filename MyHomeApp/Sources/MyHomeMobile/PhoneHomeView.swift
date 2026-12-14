import SwiftUI

/// The iPhone Home screen (docs/ios27-option-a/HomeOptionA.dc.html and HomeOptionAEvening.dc.html)
/// on the wallpaper: a glass capsule with "New scene" and "Accounts", the title and summary,
/// "On now" (the rooms as labels, each over a grid of the tiles that are on), the scenes and the
/// pinned favourites. The iPad has its own arrangement (`PadHomeContent`).
struct PhoneHomeContent: View {
    @ObservedObject var context: HomeContext
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    let layout: HomeLayout
    let onAccounts: () -> Void
    let onNewScene: () -> Void
    @State private var confirmAllOff = false

    private var screen: GlowTheme.Metrics.Screen { GlowTheme.metrics.screen }
    private var m: GlowTheme.Metrics.Phone { GlowTheme.metrics.phone }
    private var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }

    /// What is on under one room's name; the room is nil for items no room holds.
    private struct Group: Identifiable {
        let id: String
        let room: String?
        let items: [HomeItem]
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: tile.spacing), count: tile.columns)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: m.sectionSpacing) {
            capsule
            titleBlock
            onNow
            PhoneScenesSection(scenes: scenes, runs: runs, onNewScene: onNewScene)
            favorites
            ErrorLines(context: context)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, screen.sidePadding)
        .padding(.top, m.capsuleTopPadding)
        .padding(.bottom, m.sectionSpacing)
    }

    // MARK: Header

    /// One glass capsule at the top right holding two plain buttons.
    private var capsule: some View {
        HStack {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                capsuleButton(symbol: GlowTheme.metrics.scene.newIcon, label: "scenes.new", action: onNewScene)
                capsuleButton(symbol: "person", label: "home.accounts", action: onAccounts)
            }
            .padding(.horizontal, m.capsulePadding)
            .frame(height: m.capsuleHeight)
            .glowGlass(in: Capsule(), interactive: true)
        }
    }

    private func capsuleButton(symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: m.capsuleGlyph, weight: .semibold))
                .foregroundStyle(Color.glow(.paper))
                .frame(width: m.capsuleButton, height: m.capsuleButton)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: m.summarySpacing) {
            Text("home.heading")
                .font(GlowTheme.font(m.titleSize, .bold))
                .wallpaperText()
                .accessibilityAddTraits(.isHeader)
            Text(HomeText.summary(devices: context.onCount, rooms: roomsOn))
                .font(GlowTheme.font(m.summarySize, .medium))
                .wallpaperText(m.summaryOpacity)
        }
        .padding(.top, -m.titleOverlap)
    }

    /// How many rooms have something on.
    private var roomsOn: Int { context.rooms.filter { context.isOn($0) }.count }

    // MARK: On now

    private var onNow: some View {
        let items = context.onNowItems
        return VStack(alignment: .leading, spacing: m.contentSpacing) {
            HStack {
                sectionTitle("home.onNow")
                Spacer(minLength: 0)
                if !items.isEmpty { allOffButton(disabled: items.allSatisfy { context.isBusy($0) }) }
            }
            if items.isEmpty {
                Text("home.summary.allOff")
                    .font(GlowTheme.font(tile.nameSize, .semibold))
                    .foregroundStyle(Color.glow(.paper))
                    .frame(maxWidth: .infinity, minHeight: tile.minHeight)
                    .glowGlass(in: RoundedRectangle(cornerRadius: tile.radius))
            } else {
                GlassEffectContainer {
                    VStack(alignment: .leading, spacing: m.contentSpacing) {
                        ForEach(groups(of: items)) { group in
                            Text(group.room ?? String(localized: "rooms.other"))
                                .font(GlowTheme.font(m.roomLabelSize, .semibold))
                                .wallpaperText()
                                .padding(.top, m.roomLabelTopPadding)
                                .padding(.leading, m.roomLabelLeadingPadding)
                                .accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: columns, spacing: tile.spacing) {
                                ForEach(group.items) { item in
                                    ItemTile(context: context, item: item, layout: layout, turnsOff: true)
                                }
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog("home.allOff.confirm", isPresented: $confirmAllOff, titleVisibility: .visible) {
            Button("home.allOff", role: .destructive) {
                let items = context.onNowItems
                Task { for item in items { await context.setOn(item, false) } }
            }
        }
    }

    /// The items that are on, under the first room that holds each, in the rooms' order; whatever no
    /// room holds goes last.
    private func groups(of items: [HomeItem]) -> [Group] {
        var rest = items
        var result = [Group]()
        for room in context.rooms {
            let keys = Set(room.items.map(\.key))
            let mine = rest.filter { keys.contains($0.key) }
            guard !mine.isEmpty else { continue }
            rest.removeAll { keys.contains($0.key) }
            result.append(Group(id: room.id, room: room.displayName, items: mine))
        }
        if !rest.isEmpty { result.append(Group(id: "", room: nil, items: rest)) }
        return result
    }

    /// The "Turn all off" glass capsule; it asks first.
    private func allOffButton(disabled: Bool) -> some View {
        let pill = GlowTheme.metrics.allOff
        return Button { confirmAllOff = true } label: {
            HStack(spacing: pill.spacing) {
                if let icon = layout.offIcon {
                    Image(systemName: icon).font(.system(size: pill.glyphSize, weight: .heavy))
                }
                Text("home.allOff").font(GlowTheme.font(pill.textSize, .semibold))
            }
            .foregroundStyle(Color.glow(.paper))
            .padding(.horizontal, pill.horizontalPadding)
            .frame(height: pill.height)
            .glowGlass(in: Capsule(), interactive: true)
            .opacity(disabled ? pill.disabledOpacity : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    // MARK: Favorites

    private var favorites: some View {
        VStack(alignment: .leading, spacing: m.contentSpacing) {
            sectionTitle("home.favorites")
            if context.favoriteItems.isEmpty {
                favoritesHint
            } else {
                GlassEffectContainer {
                    LazyVGrid(columns: columns, spacing: tile.spacing) {
                        ForEach(context.favoriteItems) { item in
                            ItemTile(context: context, item: item, layout: layout)
                        }
                    }
                }
            }
        }
    }

    /// The glass card shown until something is pinned: a star and how to pin.
    private var favoritesHint: some View {
        let hint = GlowTheme.metrics.hint
        return HStack(spacing: hint.spacing) {
            Image(systemName: m.hintIcon)
                .font(.system(size: hint.glyphSize))
                .foregroundStyle(Color.glow(.paper))
                .accessibilityHidden(true)
            Text("home.favorites.empty")
                .font(GlowTheme.font(hint.textSize, .regular))
                .foregroundStyle(Color.glow(.paper).opacity(hint.textOpacity))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, hint.horizontalPadding)
        .padding(.vertical, hint.verticalPadding)
        .glowGlass(in: RoundedRectangle(cornerRadius: hint.radius))
    }

    private func sectionTitle(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(GlowTheme.font(m.sectionTitleSize, .bold))
            .wallpaperText()
            .accessibilityAddTraits(.isHeader)
    }
}
