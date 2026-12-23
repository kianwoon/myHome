import SwiftUI

/// The iPhone Home's scenes (docs/ios27-option-a): a two-column grid of glass tiles, each with its
/// glyph in a small translucent circle, its name and "N actions"; a running one says which step it
/// is on, and tapping it stops it. With no scenes there is one "New scene" tile. The last run's
/// short outcome sits under the grid.
struct PhoneScenesSection: View {
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    let onNewScene: () -> Void
    /// The scene whose "Run?" question is open.
    @State private var confirmingId: UUID?

    /// The one cell of the grid while there are no scenes: the "New scene" tile.
    private struct NewSceneSlot: Identifiable { let id = 0 }

    private var phone: GlowTheme.Metrics.Phone { GlowTheme.metrics.phone }
    private var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }
    private var scene: GlowTheme.Metrics.Scene { GlowTheme.metrics.scene }

    var body: some View {
        VStack(alignment: .leading, spacing: phone.contentSpacing) {
            Text("scenes.title")
                .font(GlowTheme.font(phone.sectionTitleSize, .bold))
                .wallpaperText()
                .accessibilityAddTraits(.isHeader)
            GlassEffectContainer {
                if scenes.scenes.isEmpty {
                    EqualHeightGrid(items: [NewSceneSlot()], columns: tile.columns, spacing: tile.spacing) { _ in
                        newSceneTile
                    }
                } else {
                    EqualHeightGrid(items: scenes.scenes, columns: tile.columns, spacing: tile.spacing) { item in
                        sceneTile(item)
                    }
                }
            }
            SceneWaitingText(runs: runs)
                .wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
            if let result = runs.result {
                Text(result.spokenText)
                    .font(.caption)
                    .wallpaperText(result.allSent ? GlowTheme.metrics.glass.subtextOpacity : 1)
            }
        }
    }

    private func sceneTile(_ item: MobileScene) -> some View {
        let running = runs.runningId == item.id
        let detail = running
            ? String(localized: "scenes.running \(runs.runningStep ?? 1) \(item.steps.count)")
            : String(localized: "scenes.actions \(item.actionCount)")
        // Tapping the running scene stops it.
        return Button { if running { runs.stop() } else if item.asksFirst { confirmingId = item.id } else { runs.start(item) } } label: {
            face(icon: item.icon ?? scene.defaultIcon, name: item.displayName, detail: detail)
        }
        .buttonStyle(.plain)
        .stateMotion(value: running)
        .disabled((runs.isRunning && !running) || item.steps.isEmpty)
        .sceneRunDialog(item, runs: runs, isPresented: Binding(
            get: { confirmingId == item.id }, set: { if !$0, confirmingId == item.id { confirmingId = nil } }))
    }

    private var newSceneTile: some View {
        Button(action: onNewScene) {
            face(icon: scene.newIcon, name: String(localized: "scenes.new"), detail: nil)
        }
        .buttonStyle(.plain)
    }

    /// The glass tile: glyph in a translucent circle, then the name and the detail line.
    private func face(icon: String, name: String, detail: String?) -> some View {
        let shape = RoundedRectangle(cornerRadius: tile.radius)
        return HStack(spacing: tile.contentSpacing) {
            Image(systemName: icon)
                .font(GlowTheme.font(phone.sceneGlyph, .semibold))
                .foregroundStyle(.primary)
                .glowSquare(phone.sceneCircle)
                .background(Color.primary.opacity(phone.sceneCircleOpacity), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(GlowTheme.font(tile.nameSize, .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(tile.nameLines)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(GlowTheme.font(tile.stateSize, .regular))
                        .foregroundStyle(.glassSubtext)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, tile.horizontalPadding)
        .padding(.vertical, tile.verticalPadding)
        .frame(maxWidth: .infinity, minHeight: tile.minHeight, maxHeight: .infinity, alignment: .leading)
        .glowGlass(in: shape, interactive: true)
        .contentShape(shape)
    }
}
