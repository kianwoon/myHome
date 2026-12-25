import HomeReach
import SwiftUI

/// One scene as a full-width card (docs/ios27-option-a/ScenesOptionA.dc.html), on the Scenes tab and
/// the iPad Home. Idle: glass, the scene's icon in a translucent circle, its name, "N actions" and a
/// prominent "Run" capsule. Running: the card stays glass and takes the tiles' light stripe in the
/// app's accent colour, the icon on a solid accent circle, "Running, step X of Y", a "Stop" capsule
/// and a segmented progress bar (a full segment per step reached). `onEdit`, when given, is what
/// tapping the rest of the card does.
struct SceneCard: View {
    let scene: MobileScene
    @ObservedObject var runs: SceneRunModel
    var onEdit: (() -> Void)?
    @State private var confirmRun = false

    private var m: GlowTheme.Metrics.SceneCard { GlowTheme.metrics.sceneCard }
    private var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }
    private var phone: GlowTheme.Metrics.Phone { GlowTheme.metrics.phone }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: tile.radius) }
    private var running: Bool { runs.runningId == scene.id }

    var body: some View {
        // The stripe is part of the glass's content, as on a tile (an overlay after the glass blurs).
        face.lightStripe(running ? Color.accentColor : nil)
            .glowGlass(in: shape, interactive: onEdit != nil)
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
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Text(detail)
                        .font(GlowTheme.font(m.detailSize, .regular))
                        .foregroundStyle(Color.glassSubtext)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                button
            }
            if running { progress }
        }
        .padding(m.padding)
        // Room for the stripe on every card, so the words never move when a run starts.
        .padding(.leading, tile.stripeGap)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var detail: String {
        running
            ? String(localized: "scenes.running.step \(runs.runningStep ?? 1) \(scene.steps.count)")
            : String(localized: "scenes.actions \(scene.actionCount)")
    }

    /// The scene's glyph in a translucent circle; on a solid accent circle while the scene runs (a lit
    /// tile's icon).
    private var icon: some View {
        Image(systemName: scene.icon ?? GlowTheme.metrics.scene.defaultIcon)
            .font(GlowTheme.font(phone.sceneGlyph, .semibold))
            .glowSquare(phone.sceneCircle)
            .background(running ? Color.clear : Color.primary.opacity(phone.sceneCircleOpacity), in: Circle())
            .litIcon(running ? Color.accentColor : nil)
            .accessibilityHidden(true)
    }

    /// "Run", or "Stop" while this scene runs. Another scene's run, or a scene with no steps, disables Run.
    private var button: some View {
        Button { if running { runs.stop() } else if scene.asksFirst { confirmRun = true } else { runs.start(scene) } } label: {
            let words = Text(running ? "scenes.stop" : "scenes.run")
                .font(GlowTheme.font(m.capsuleTextSize, .semibold))
                .padding(.horizontal, m.capsulePadding)
                .glowMinHeight(m.capsuleHeight)
            Group {
                if running {
                    words.foregroundStyle(.primary).glowGlassFill(in: Capsule())
                } else {
                    words.glowProminent(in: Capsule(), onGlass: true)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!running && (runs.isRunning || scene.steps.isEmpty))
        .sceneRunDialog(scene, runs: runs, isPresented: $confirmRun)
    }

    /// One segment per step: full up to the step now running, faint after.
    private var progress: some View {
        GlowSegmentProgress(total: scene.steps.count, done: runs.runningStep ?? 0)
    }
}

/// The app's one progress row, on a running scene and on the "Brightness" bar: a segment per item,
/// `done` full from the leading edge, `failed` red from the trailing edge, the rest faint. Too many
/// items for the width make one plain bar in the same proportions.
struct GlowSegmentProgress: View {
    let total: Int
    let done: Int
    var failed = 0

    private var m: GlowTheme.Metrics.SceneCard { GlowTheme.metrics.sceneCard }

    var body: some View {
        GeometryReader { space in
            if LitProgress.fitsSegments(total, width: space.size.width, spacing: m.progressSpacing, minimum: m.progressHeight) {
                HStack(spacing: m.progressSpacing) {
                    ForEach(0..<total, id: \.self) { index in
                        RoundedRectangle(cornerRadius: m.progressRadius).fill(colour(index))
                    }
                }
            } else if total > 0 {
                let unit = space.size.width / Double(total)
                HStack(spacing: 0) {
                    Color.primary.opacity(1).frame(width: unit * Double(done))
                    Color.primary.opacity(m.progressRestOpacity)
                    Color.glow(.dangerText).frame(width: unit * Double(failed))
                }
                .clipShape(RoundedRectangle(cornerRadius: m.progressRadius))
            }
        }
        .frame(height: m.progressHeight)
        .accessibilityHidden(true)
    }

    private func colour(_ index: Int) -> Color {
        if index >= done, index >= total - failed { return .glow(.dangerText) }
        // Full is an opacity too: on glass a bare `.primary` fill is drawn faint, and fades through dark.
        return .primary.opacity(index < done ? 1 : m.progressRestOpacity)
    }
}
