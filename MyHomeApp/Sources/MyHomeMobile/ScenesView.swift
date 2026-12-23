import SwiftUI

/// Scenes tab (docs/ios27-option-a/ScenesOptionA.dc.html) on the wallpaper: a glass + button (adds a
/// scene and opens it), the large title and a card per scene (`SceneCard`). Tapping a card opens its
/// editor; swiping or the long-press menu deletes it; Edit (shown with two or more scenes) reorders.
struct ScenesView: View {
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    @ObservedObject var context: HomeContext
    @State private var path: [UUID] = []

    private var screen: GlowTheme.Metrics.Screen { GlowTheme.metrics.screen }
    private var controls: GlowTheme.Metrics.Controls { GlowTheme.metrics.controls }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                header
                if runs.waitEndsAt != nil {
                    SceneWaitingText(runs: runs)
                        .wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
                        .listRow()
                }
                if let result = runs.result, runs.resultSceneId != nil {
                    Text(result.spokenText)
                        .font(.callout)
                        .wallpaperText(result.allSent ? GlowTheme.metrics.glass.subtextOpacity : 1)
                        .listRow()
                }
                ForEach(scenes.scenes) { scene in
                    SceneCard(scene: scene, runs: runs) { path.append(scene.id) }
                        .contextMenu {
                            Button { path.append(scene.id) } label: { Label("scenes.edit", systemImage: "pencil") }
                            Button(role: .destructive) { scenes.delete(id: scene.id) } label: {
                                Label("scenes.delete", systemImage: "trash")
                            }
                        }
                        .listRow()
                }
                .onDelete { offsets in
                    let ids = offsets.map { scenes.scenes[$0].id }
                    ids.forEach(scenes.delete)
                }
                .onMove(perform: scenes.move)
            }
            .listStyle(.plain)
            .listRowSpacing(GlowTheme.metrics.sceneCard.spacing)
            .glowScreen()
            .overlay {
                if scenes.scenes.isEmpty {
                    ContentUnavailableView {
                        Label("scenes.empty.title", systemImage: "sparkles")
                    } description: {
                        Text("scenes.empty.hint")
                    }
                    // Drawn straight on the wallpaper: light text in both appearances.
                    .environment(\.colorScheme, .dark)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { id in
                SceneEditorView(sceneID: id, scenes: scenes, runs: runs, context: context)
            }
        }
        .fontDesign(GlowTheme.fontDesign)
    }

    /// The glass + (and Edit) at the top right, then the title.
    private var header: some View {
        VStack(alignment: .leading, spacing: controls.titleSpacing) {
            HStack(spacing: controls.buttonSpacing) {
                Spacer(minLength: 0)
                if scenes.scenes.count > 1 { EditButton().buttonStyle(.glass) }
                GlowRoundButton(symbol: "plus", label: "scenes.add", glass: true, action: addScene)
            }
            GlowTitle(key: "tab.scenes").padding(.top, -controls.titleOverlap)
        }
        .listRow()
    }

    private func addScene() {
        let scene = scenes.makeNewScene()
        scenes.add(scene)
        path.append(scene.id)
    }
}

private extension View {
    /// A list row with no chrome: the wallpaper shows through, the content keeps the screen's side padding.
    func listRow() -> some View {
        let side = GlowTheme.metrics.screen.sidePadding
        return listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: side, bottom: 0, trailing: side))
    }
}

extension View {
    /// "Run <scene>?" with its action count, for a scene that asks first. Goes on the control that was
    /// tapped, so the iPad's popover points at it.
    func sceneRunDialog(_ scene: MobileScene, runs: SceneRunModel, isPresented: Binding<Bool>) -> some View {
        confirmationDialog("scenes.run.confirm \(scene.displayName)", isPresented: isPresented, titleVisibility: .visible) {
            Button("scenes.run") { runs.start(scene) }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("scenes.actions \(scene.actionCount)")
        }
    }
}

/// "Waiting 0:12" with a live countdown while a scene is in a wait step; nothing otherwise.
struct SceneWaitingText: View {
    @ObservedObject var runs: SceneRunModel

    var body: some View {
        if let endsAt = runs.waitEndsAt {
            HStack {
                Image(systemName: "clock")
                Text("scene.waiting")
                Text(endsAt, style: .timer).monospacedDigit()
            }
            .font(.callout)
            .foregroundStyle(.glassSubtext)
        }
    }
}

/// A run's per-step account; red when something was not sent.
struct SceneResultText: View {
    let result: SceneRunResult

    var body: some View {
        Text(result.detailText)
            .font(.callout)
            .foregroundStyle(result.allSent ? Color.glassSubtext : Color.glow(.dangerText))
    }
}
