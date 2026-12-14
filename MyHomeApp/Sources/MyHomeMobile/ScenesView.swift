import SwiftUI

/// Scenes tab: every scene with a Run button, a link to its editor, a + button
/// that adds a scene and opens it, and swipe to delete.
struct ScenesView: View {
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    @ObservedObject var context: HomeContext
    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if runs.waitEndsAt != nil { Section { SceneWaitingText(runs: runs) } }
                if let result = runs.result, runs.resultSceneId != nil {
                    Section { SceneResultText(result: result) }
                }
                ForEach(scenes.scenes) { scene in row(scene) }
                    .onDelete { offsets in
                        let ids = offsets.map { scenes.scenes[$0].id }
                        ids.forEach(scenes.delete)
                    }
                    .onMove(perform: scenes.move)
            }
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
            .navigationTitle("tab.scenes")
            // The bar's title and buttons sit on the wallpaper too: white in both appearances.
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationDestination(for: UUID.self) { id in
                SceneEditorView(sceneID: id, scenes: scenes, runs: runs, context: context)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if scenes.scenes.count > 1 { EditButton() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: addScene) { Label("scenes.add", systemImage: "plus") }
                }
            }
        }
    }

    private func row(_ scene: MobileScene) -> some View {
        HStack {
            NavigationLink(value: scene.id) {
                VStack(alignment: .leading) {
                    Text(scene.displayName)
                    Text("scenes.steps \(scene.steps.count)").font(.caption).foregroundStyle(.secondary)
                    SceneColourStrip(scene: scene)
                }
            }
            RunSceneButton(scene: scene, runs: runs)
        }
    }

    private func addScene() {
        let scene = scenes.makeNewScene()
        scenes.add(scene)
        path.append(scene.id)
    }
}

/// The play button of a scene. While that scene runs it becomes Stop; it is disabled while another scene runs.
struct RunSceneButton: View {
    let scene: MobileScene
    @ObservedObject var runs: SceneRunModel

    var body: some View {
        let running = runs.runningId == scene.id
        Button { if running { runs.stop() } else { runs.start(scene) } } label: {
            if running {
                Label("scenes.stop", systemImage: "stop.fill").labelStyle(.iconOnly)
            } else {
                Label("scenes.run", systemImage: "play.fill").labelStyle(.iconOnly)
            }
        }
        .buttonStyle(.borderless)
        .disabled((runs.isRunning && !running) || scene.steps.isEmpty)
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
            .foregroundStyle(.secondary)
        }
    }
}

/// A run's per-step account; orange when something was not sent.
struct SceneResultText: View {
    let result: SceneRunResult

    var body: some View {
        Text(result.detailText)
            .font(.callout)
            .foregroundStyle(result.allSent ? Color.secondary : Color.orange)
    }
}
