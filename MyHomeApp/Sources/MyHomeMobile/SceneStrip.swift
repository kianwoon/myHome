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
            // The strip takes the name's width: an overlay, with room reserved under the name.
            .padding(.bottom, SceneColourStrip.hasSegments(scene) ? layout.gridSpacing : 0)
            .overlay(alignment: .bottom) { SceneColourStrip(scene: scene, layout: layout) }
        }
        .buttonStyle(.bordered)
        .disabled((runs.isRunning && !running) || scene.steps.isEmpty)
    }
}

/// A thin strip of segments under a scene's name, one per step that does something, showing
/// what the scene will set: a light's colour or white, `.quaternary` for off, `.primary` for
/// any other on. Decorative: the scene's name already says what the button is.
struct SceneColourStrip: View {
    let scene: MobileScene
    let layout: HomeLayout

    var body: some View {
        if Self.hasSegments(scene) {
            HStack(spacing: layout.gridSpacing / 4) {
                ForEach(scene.steps.filter(Self.shows)) { step in
                    Capsule().fill(Self.segment(step.action)).frame(maxWidth: .infinity)
                }
            }
            .frame(height: layout.gridSpacing / 2)
            .accessibilityHidden(true)
        }
    }

    static func hasSegments(_ scene: MobileScene) -> Bool { scene.steps.contains(where: shows) }

    /// Waits set nothing, and an unreadable step never runs.
    private static func shows(_ step: MobileSceneStep) -> Bool {
        switch step.action {
        case .wait, .unsupported: return false
        default: return true
        }
    }

    private static func segment(_ action: MobileSceneAction) -> AnyShapeStyle {
        switch action {
        case .power(false):
            return AnyShapeStyle(.quaternary)
        case .light(let look):
            return AnyShapeStyle(LightTint.rgb(look).map(LightTint.color) ?? OnLook.fill)
        default:
            return AnyShapeStyle(OnLook.fill)
        }
    }
}
