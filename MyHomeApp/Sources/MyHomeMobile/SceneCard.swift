import SwiftUI

/// One scene as a full-width card (docs/ios27-option-a/ScenesOptionA.dc.html), on the Scenes tab and
/// the iPad Home. Idle: glass, the scene's icon in a translucent circle, its name, "N actions" and a
/// near-white "Run" capsule. Running: the card turns near-white with black text, the icon circle
/// dark, "Running, step X of Y", a "Stop" capsule and a segmented progress bar (a dark segment per
/// step reached). `onEdit`, when given, is what tapping the rest of the card does.
struct SceneCard: View {
    let scene: MobileScene
    @ObservedObject var runs: SceneRunModel
    var onEdit: (() -> Void)?

    private var m: GlowTheme.Metrics.SceneCard { GlowTheme.metrics.sceneCard }
    private var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }
    private var phone: GlowTheme.Metrics.Phone { GlowTheme.metrics.phone }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: tile.radius) }
    private var running: Bool { runs.runningId == scene.id }

    var body: some View {
        Group {
            if running {
                face.background { litFill }
            } else {
                face.glowGlass(in: shape, interactive: onEdit != nil)
            }
        }
        .contentShape(shape)
        .onTapGesture { onEdit?() }
        .stateMotion(value: running)
        .accessibilityElement(children: .contain)
    }

    private var face: some View {
        VStack(alignment: .leading, spacing: m.contentSpacing) {
            HStack(spacing: m.contentSpacing) {
                icon
                VStack(alignment: .leading, spacing: 0) {
                    Text(scene.displayName)
                        .font(GlowTheme.font(m.nameSize, .bold))
                        .foregroundStyle(running ? Color.glow(.ink) : Color.primary)
                        .lineLimit(1)
                    Text(detail)
                        .font(GlowTheme.font(m.detailSize, .regular))
                        .foregroundStyle(running ? Color.glow(.tileSubtext) : Color.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                button
            }
            if running { progress }
        }
        .padding(m.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var detail: String {
        running
            ? String(localized: "scenes.running.step \(runs.runningStep ?? 1) \(scene.steps.count)")
            : String(localized: "scenes.actions \(scene.steps.count)")
    }

    /// The scene's glyph in a translucent circle; dark while the scene runs.
    private var icon: some View {
        Image(systemName: scene.icon ?? GlowTheme.metrics.scene.defaultIcon)
            .font(.system(size: phone.sceneGlyph, weight: .semibold))
            .foregroundStyle(running ? Color.glow(.paper) : Color.primary)
            .frame(width: phone.sceneCircle, height: phone.sceneCircle)
            .background(running ? Color.glow(.ink) : Color.primary.opacity(phone.sceneCircleOpacity), in: Circle())
            .accessibilityHidden(true)
    }

    /// "Run", or "Stop" while this scene runs. Another scene's run, or a scene with no steps, disables Run.
    private var button: some View {
        Button { if running { runs.stop() } else { runs.start(scene) } } label: {
            Text(running ? "scenes.stop" : "scenes.run")
                .font(GlowTheme.font(m.capsuleTextSize, .semibold))
                .foregroundStyle(Color.glow(.ink))
                .padding(.horizontal, m.capsulePadding)
                .frame(height: m.capsuleHeight)
                .background(running ? Color.glow(.ink).opacity(m.stopFillOpacity)
                                    : Color.glow(.paper).opacity(tile.onFillOpacity), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!running && (runs.isRunning || scene.steps.isEmpty))
    }

    /// One segment per step: dark up to the step now running, faint after.
    private var progress: some View {
        HStack(spacing: m.progressSpacing) {
            ForEach(0..<scene.steps.count, id: \.self) { index in
                RoundedRectangle(cornerRadius: m.progressRadius)
                    .fill(Color.glow(.ink).opacity(index < (runs.runningStep ?? 0) ? 1 : m.progressRestOpacity))
                    .frame(height: m.progressHeight)
            }
        }
        .accessibilityHidden(true)
    }

    private var litFill: some View {
        shape.fill(Color.glow(.paper).opacity(tile.onFillOpacity))
            .shadow(color: Color.glow(.ink).opacity(tile.onShadowOpacity),
                    radius: GlowTheme.radius(forBlur: tile.onShadowBlur), x: 0, y: tile.onShadowOffsetY)
    }
}
