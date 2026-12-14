import SwiftUI

/// Home tab ("Glow", docs/glow-mockup/Main.dc.html): on the iPhone a header (greeting, summary,
/// Accounts button), the "On now" chips, the scene cards and a two-column grid of tiles, over a
/// halo of the brightest lit light. The iPad has its own arrangement (`PadHomeContent`, from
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
        let scene = MobileScene()
        scenes.add(scene)
        newSceneID = scene.id
    }

    private var newSceneBinding: Binding<Bool> {
        Binding(get: { newSceneID != nil }, set: { if !$0 { newSceneID = nil } })
    }

    /// The pinned items; until anything is pinned, every light group and device, so Home is full —
    /// lights first, then what is on, as in the design.
    private var gridItems: [HomeItem] {
        let pinned = context.favoriteItems
        guard pinned.isEmpty else { return pinned }
        let all = context.allItems
        func rank(_ item: HomeItem) -> Int {
            let light: Bool
            if case .lights = item { light = true } else { light = false }
            return (light ? 0 : 2) + (context.isOn(item) == true ? 0 : 1)
        }
        return all.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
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
                Text("home.favorites.empty")
                    .font(GlowTheme.font(GlowTheme.metrics.tile.stateSize, .regular))
                    .foregroundStyle(Color.glow(.textMuted))
                    .lineLimit(1)
            }
            LazyVGrid(columns: columns, spacing: GlowTheme.metrics.tile.spacing) {
                ForEach(gridItems) { item in
                    ItemTile(context: context, item: item, layout: layout)
                }
            }
        }
        .padding(.horizontal, screen.sidePadding)
    }
}
