import SwiftUI

/// The iPhone Home screen (docs/ios27-option-a/HomeOptionA.dc.html and HomeOptionAEvening.dc.html)
/// on the wallpaper: a glass capsule with "New scene" and "Accounts", the title and summary,
/// "On now" (`OnNowSection`), the scenes and the pinned favourites. The iPad has its own
/// arrangement (`PadHomeContent`).
struct PhoneHomeContent: View {
    @ObservedObject var context: HomeContext
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    let layout: HomeLayout
    let onAccounts: () -> Void
    let onNewScene: () -> Void

    private var screen: GlowTheme.Metrics.Screen { GlowTheme.metrics.screen }
    private var m: GlowTheme.Metrics.Phone { GlowTheme.metrics.phone }
    private var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }

    var body: some View {
        VStack(alignment: .leading, spacing: m.sectionSpacing) {
            capsule
            titleBlock
            OnNowSection(context: context, layout: layout, columns: tile.columns, titleSize: m.sectionTitleSize)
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
                .foregroundStyle(.primary)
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

    // MARK: Favorites

    private var favorites: some View {
        VStack(alignment: .leading, spacing: m.contentSpacing) {
            sectionTitle("home.favorites")
            if context.favoriteItems.isEmpty {
                favoritesHint
            } else {
                GlassEffectContainer {
                    EqualHeightGrid(items: context.favoriteItems, columns: tile.columns, spacing: tile.spacing) { item in
                        ItemTile(context: context, item: item, layout: layout)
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
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
            Text("home.favorites.empty")
                .font(GlowTheme.font(hint.textSize, .regular))
                .foregroundStyle(.secondary)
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
