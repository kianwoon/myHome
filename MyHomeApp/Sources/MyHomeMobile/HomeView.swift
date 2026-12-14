import SwiftUI

/// Home tab ("Glow", docs/glow-mockup/Main.dc.html): on the iPhone a header (greeting, summary,
/// Accounts button), the "On now" list by room, the scene cards and the pinned tiles (a hint card
/// until something is pinned), over a halo of the brightest lit light. The iPad has its own arrangement (`PadHomeContent`, from
/// docs/glow-mockup/iPadHome.dc.html) inside the sidebar shell.
struct HomeView: View {
    @ObservedObject var context: HomeContext
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    let layout: HomeLayout
    let onAccounts: () -> Void
    /// Opens the Voice section (the iPad's voice card).
    var onOpenVoice: () -> Void = {}
    /// The scene just added from the "New scene" card, open in the editor sheet.
    @State private var newSceneID: UUID?
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var screen: GlowTheme.Metrics.Screen { GlowTheme.metrics.screen }
    private var compact: Bool { sizeClass != .regular }

    var body: some View {
        NavigationStack {
            ScrollView {
                if compact {
                    VStack(alignment: .leading, spacing: screen.sectionSpacing) {
                        HomeHeader(devicesOn: context.onCount, roomsOn: roomsOn, onAccounts: onAccounts)
                            .padding(.horizontal, screen.sidePadding)
                        OnNowSection(context: context, layout: layout)
                        SceneStrip(scenes: scenes, runs: runs, onNewScene: addScene)
                        favorites
                        ErrorLines(context: context).padding(.horizontal, screen.sidePadding)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, screen.headerTopPadding)
                    .padding(.bottom, screen.sectionSpacing)
                } else {
                    PadHomeContent(context: context, scenes: scenes, runs: runs, layout: layout,
                                   onNewScene: addScene, onOpenVoice: onOpenVoice)
                }
            }
            .background { AmbientHalo(colour: context.haloColour, pad: !compact) }
            .refreshable { await context.refresh(userInitiated: true) }
            // The header stands in for the navigation bar's title; on the iPad the Accounts button is
            // the sidebar's.
            .navigationTitle("")
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: newSceneBinding) {
                if let id = newSceneID {
                    NavigationStack {
                        SceneEditorView(sceneID: id, scenes: scenes, runs: runs, context: context)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("accounts.done") { newSceneID = nil }
                                }
                            }
                    }
                }
            }
        }
        .fontDesign(.rounded)
    }

    /// How many rooms have something on.
    private var roomsOn: Int { context.rooms.filter { context.isOn($0) }.count }

    /// The "New scene" card: adds an empty scene and opens it in the editor.
    private func addScene() {
        let scene = scenes.makeNewScene()
        scenes.add(scene)
        newSceneID = scene.id
    }

    private var newSceneBinding: Binding<Bool> {
        Binding(get: { newSceneID != nil }, set: { if !$0 { newSceneID = nil } })
    }

    /// Two flexible columns on the iPhone; the layout's adaptive columns on the iPad.
    private var columns: [GridItem] {
        let tile = GlowTheme.metrics.tile
        if compact {
            return Array(repeating: GridItem(.flexible(), spacing: tile.spacing), count: tile.columns)
        }
        return layout.tileColumns(sizeClass)
    }

    private var favorites: some View {
        VStack(alignment: .leading, spacing: screen.contentSpacing) {
            Text("home.favorites")
                .font(GlowTheme.font(screen.sectionTitleSize, .heavy))
                .foregroundStyle(Color.glow(.text))
                .accessibilityAddTraits(.isHeader)
            if context.favoriteItems.isEmpty {
                favoritesHint
            } else {
                LazyVGrid(columns: columns, spacing: GlowTheme.metrics.tile.spacing) {
                    ForEach(context.favoriteItems) { item in
                        ItemTile(context: context, item: item, layout: layout)
                    }
                }
            }
        }
        .padding(.horizontal, screen.sidePadding)
    }

    /// The dashed card shown until something is pinned: a star and how to pin.
    private var favoritesHint: some View {
        let m = GlowTheme.metrics.hint
        let dashes = GlowTheme.metrics.empty
        return HStack(spacing: m.spacing) {
            Image(systemName: "star")
                .font(.system(size: m.glyphSize, weight: .semibold))
                .foregroundStyle(Color.glow(.textMuted))
                .frame(width: m.iconSize, height: m.iconSize)
                .background(Color.glow(.control), in: Circle())
                .accessibilityHidden(true)
            Text("home.favorites.empty")
                .font(GlowTheme.font(m.textSize, .regular))
                .foregroundStyle(Color.glow(.textSecondary))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, m.horizontalPadding)
        .padding(.vertical, m.verticalPadding)
        .overlay(
            RoundedRectangle(cornerRadius: m.radius)
                .strokeBorder(Color.glow(.dashed), style: StrokeStyle(lineWidth: dashes.lineWidth, dash: dashes.dash.map { CGFloat($0) })))
    }
}
