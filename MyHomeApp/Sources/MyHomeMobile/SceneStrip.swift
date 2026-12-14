import BriturnCloud
import SwiftUI

/// Home's scenes section (Glow): one card per scene with its icon, name and a strip of what it
/// sets; the running scene is outlined and says which step it is on. With no scenes there is one
/// "New scene" card. The last run's short outcome sits under the cards.
struct SceneStrip: View {
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    /// Opens the new-scene flow.
    let onNewScene: () -> Void
    /// The iPad Home: the cards fill a grid of columns (the page supplies the side margins) instead
    /// of scrolling sideways.
    var grid = false

    private var screen: GlowTheme.Metrics.Screen { GlowTheme.metrics.screen }
    private var m: GlowTheme.Metrics.Scene { GlowTheme.metrics.scene }
    private var pad: GlowTheme.Metrics.Pad { GlowTheme.metrics.pad }
    private var sideMargin: Double { grid ? 0 : screen.sidePadding }

    var body: some View {
        VStack(alignment: .leading, spacing: grid ? pad.home.contentSpacing : screen.contentSpacing) {
            Text("scenes.title")
                .font(GlowTheme.font(grid ? pad.home.sectionTitleSize : screen.sectionTitleSize, .heavy))
                .wallpaperText()
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, sideMargin)
            if grid {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: pad.scenes.spacing), count: pad.scenes.columns),
                          spacing: pad.scenes.spacing) { cards }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: m.spacing) { cards }
                }
                .contentMargins(.horizontal, screen.sidePadding, for: .scrollContent)
            }
            Group {
                SceneWaitingText(runs: runs)
                if let result = runs.result {
                    Text(result.spokenText)
                        .font(.caption)
                        .foregroundStyle(result.allSent ? Color.glow(.paper).opacity(GlowTheme.metrics.glass.subtextOpacity) : Color.glow(.warnText))
                }
            }
            .padding(.horizontal, sideMargin)
        }
    }

    @ViewBuilder private var cards: some View {
        if scenes.scenes.isEmpty {
            newSceneCard
        } else {
            ForEach(scenes.scenes) { scene in card(scene) }
        }
    }

    private func card(_ scene: MobileScene) -> some View {
        let running = runs.runningId == scene.id
        // Tapping the running scene stops it.
        return Button { if running { runs.stop() } else { runs.start(scene) } } label: {
            SceneCardFace(icon: scene.icon ?? m.defaultIcon, name: scene.displayName, running: running, grid: grid) {
                if running {
                    Text("scenes.running \(runs.runningStep ?? 1) \(scene.steps.count)")
                        .font(GlowTheme.font(m.pillSize, .heavy))
                        .foregroundStyle(Color.glow(.ink))
                        .padding(.horizontal, m.pillHorizontalPadding)
                        .padding(.vertical, m.pillVerticalPadding)
                        .background(Color.glow(.paper), in: RoundedRectangle(cornerRadius: m.pillRadius))
                }
            } strip: {
                SceneColourStrip(scene: scene)
            }
        }
        .buttonStyle(.plain)
        .stateMotion(value: running)
        .disabled((runs.isRunning && !running) || scene.steps.isEmpty)
    }

    private var newSceneCard: some View {
        Button(action: onNewScene) {
            SceneCardFace(icon: m.newIcon, name: String(localized: "scenes.new"), running: false, grid: grid) {
                EmptyView()
            } strip: {
                EmptyView()
            }
        }
        .buttonStyle(.plain)
    }
}

/// The look of one scene card: icon at the top-left, a trailing badge, the name and a strip.
private struct SceneCardFace<Badge: View, Strip: View>: View {
    let icon: String
    let name: String
    let running: Bool
    /// In the iPad grid the card takes its column's width and the grid's height.
    var grid = false
    @ViewBuilder let badge: () -> Badge
    @ViewBuilder let strip: () -> Strip

    private var m: GlowTheme.Metrics.Scene { GlowTheme.metrics.scene }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: icon)
                    .font(.system(size: m.iconSize, weight: .semibold))
                    .foregroundStyle(Color.glow(.paper))
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                badge()
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: m.stripTopSpacing) {
                Text(name)
                    .font(GlowTheme.font(m.nameSize, .heavy))
                    .foregroundStyle(Color.glow(.paper))
                    .lineLimit(1)
                strip()
            }
        }
        .padding(.horizontal, m.horizontalPadding)
        .padding(.vertical, m.verticalPadding)
        .frame(width: grid ? nil : m.width, height: grid ? GlowTheme.metrics.pad.scenes.height : m.height, alignment: .topLeading)
        .frame(maxWidth: grid ? .infinity : nil, alignment: .topLeading)
        .background { RoundedRectangle(cornerRadius: m.radius).fill(.clear).glowGlass(in: RoundedRectangle(cornerRadius: m.radius), interactive: true) }
        .overlay {
            if running {
                RoundedRectangle(cornerRadius: m.radius).strokeBorder(Color.glow(.paper), lineWidth: m.runningBorderWidth)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: m.radius))
    }
}

/// A thin strip of segments under a scene's name, one per step that does something, showing what
/// the scene will set: a light's colour (dimmer for a dimmer light) or white, the off colour for
/// off, the neutral on colour for any other on. Decorative: the scene's name already says what
/// the button is.
struct SceneColourStrip: View {
    let scene: MobileScene

    private var m: GlowTheme.Metrics.Scene { GlowTheme.metrics.scene }

    var body: some View {
        if Self.hasSegments(scene) {
            HStack(spacing: m.stripSpacing) {
                ForEach(scene.steps.filter(Self.shows)) { step in
                    segment(step.action)
                        .frame(maxWidth: .infinity)
                        .frame(height: m.stripHeight)
                }
            }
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

    private func segment(_ action: MobileSceneAction) -> some View {
        let shape = RoundedRectangle(cornerRadius: m.stripRadius)
        switch action {
        case .power(false):
            return shape.fill(Color.glow(.segmentOff))
        case .light(let look):
            let colour = LightTint.rgb(look).map(LightTint.color) ?? Color.glow(.onFill)
            return shape.fill(colour.opacity(opacity(of: look)))
        default:
            return shape.fill(Color.glow(.onFill))
        }
    }

    /// A dimmer light draws fainter, but never below the configured least.
    private func opacity(of look: LightLook) -> Double {
        let percent: Int
        switch look {
        case .brightness(let level), .white(_, let level), .colour(_, let level): percent = level
        }
        return min(1, max(m.segmentMinOpacity, Double(percent) / Double(BriturnControlRange.percent.upperBound)))
    }
}
