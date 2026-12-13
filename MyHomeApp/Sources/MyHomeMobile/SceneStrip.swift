import SwiftUI

/// Home tab strip: one run button per scene and the last run's short outcome.
/// Shown only when at least one scene exists.
struct SceneStrip: View {
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    let layout: HomeLayout

    var body: some View {
        if !scenes.scenes.isEmpty {
            VStack(alignment: .leading, spacing: layout.gridSpacing / 2) {
                Text("scenes.title").font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: layout.gridSpacing / 2) {
                        ForEach(scenes.scenes) { scene in button(scene) }
                    }
                }
                SceneWaitingText(runs: runs)
                if let result = runs.result {
                    Text(result.spokenText)
                        .font(.caption)
                        .foregroundStyle(result.allSent ? Color.secondary : Color.orange)
                }
            }
        }
    }

    private func button(_ scene: MobileScene) -> some View {
        let running = runs.runningId == scene.id
        // Tapping the running scene stops it.
        return Button { if running { runs.stop() } else { runs.start(scene) } } label: {
            HStack(spacing: layout.gridSpacing / 4) {
                if running { ProgressView() }
                Text(scene.displayName).lineLimit(1)
            }
        }
        .buttonStyle(.bordered)
        .disabled((runs.isRunning && !running) || scene.steps.isEmpty)
    }
}
