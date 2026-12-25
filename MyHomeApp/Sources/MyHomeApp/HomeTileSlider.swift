// The tile's inline slider, as the design board draws it (and as the iPad's GlowSlider does): a
// thin track with the level filled in, a round paper thumb with a soft shadow, and faint ticks for a
// stepped value. Only tiles ask for it (`homeSliderLook`); rows and the details panel keep the
// native slider. Colours and sizes: MacTheme.plist `Glow.macSlider`.
import MyHomeCore
import SwiftUI

/// The colours a tile's slider is drawn in, picked by the tile from its state and the Day/Night phase.
struct HomeSliderLook: Equatable {
    var track: Color
    var fill: Color

    /// An off (glass) tile: paper at Night, ink by Day, at the configured opacities. No phase (no day
    /// hours set) draws as Night, as the tile's own colour scheme does.
    static func glass(_ look: MacGlowLook, phase: DayPhase?) -> HomeSliderLook {
        let slider = look.macSlider
        let base = phase == .day ? look.ink.color : look.paper.color
        let fill = phase == .day ? slider.offFillDayOpacity : slider.offFillNightOpacity
        return HomeSliderLook(track: base.opacity(slider.offTrackOpacity), fill: base.opacity(fill))
    }
}

private struct HomeSliderLookKey: EnvironmentKey {
    static let defaultValue: HomeSliderLook? = nil
}

extension EnvironmentValues {
    /// Set by a tile: its sliders draw the board's slider in these colours. Nil elsewhere (native slider).
    var homeSliderLook: HomeSliderLook? {
        get { self[HomeSliderLookKey.self] }
        set { self[HomeSliderLookKey.self] = newValue }
    }
}

/// The board's slider. It only edits `level`; `editing` reports a drag's start and end, as the
/// native slider's `onEditingChanged` does, so the owner commits on release.
struct HomeTileSlider: View {
    @Binding var level: Double
    let range: ClosedRange<Double>
    let step: Double?
    let colours: HomeSliderLook
    let label: String
    var spokenValue: String?
    let editing: (Bool) -> Void

    @State private var dragging = false

    private var metrics: MacGlowLook.MacSlider? { MacTheme.look?.macSlider }

    var body: some View {
        if let metrics, let look = MacTheme.look {
            track(metrics, look: look)
        }
    }

    private func track(_ m: MacGlowLook.MacSlider, look: MacGlowLook) -> some View {
        let thumb = CGFloat(m.thumbSize)
        let height = CGFloat(m.trackHeight)
        return GeometryReader { box in
            let travel = max(box.size.width - thumb, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(colours.track).frame(height: height)
                Capsule().fill(colours.fill)
                    .frame(width: thumb / 2 + travel * fraction, height: height)
                ticks(m, travel: travel, inset: thumb / 2)
                Circle()
                    .fill(look.paper.color)
                    .frame(width: thumb, height: thumb)
                    .shadow(color: look.ink.color.opacity(m.thumbShadowOpacity),
                            radius: MacGlowLook.radius(forBlur: m.thumbShadowBlur), y: m.thumbShadowOffsetY)
                    .offset(x: travel * fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if !dragging {
                        dragging = true
                        editing(true)
                    }
                    let share = min(1, max(0, Double((drag.location.x - thumb / 2) / travel)))
                    level = snapped(range.lowerBound + share * (range.upperBound - range.lowerBound))
                }
                .onEnded { _ in
                    dragging = false
                    editing(false)
                })
        }
        .frame(height: thumb)
        // To VoiceOver, keyboard access and automation it is the native slider, with its label and steps.
        .accessibilityRepresentation {
            if let step {
                Slider(value: $level, in: range, step: step, onEditingChanged: editing)
            } else {
                Slider(value: $level, in: range, onEditingChanged: editing)
            }
        }
        .accessibilityLabel(label)
        .modifier(SpokenValue(text: spokenValue))
    }

    /// Replaces the slider's own spoken value only where the owner gives one. No branch: the
    /// override can appear mid-drag, and a new view identity would drop the drag.
    private struct SpokenValue: ViewModifier {
        let text: String?

        func body(content: Content) -> some View {
            content.accessibilityValue(Text(text ?? ""), isEnabled: text != nil)
        }
    }

    /// A stepped value's stops, as faint marks across the track.
    @ViewBuilder
    private func ticks(_ m: MacGlowLook.MacSlider, travel: CGFloat, inset: CGFloat) -> some View {
        if let step, step > 0, range.upperBound > range.lowerBound {
            let span = range.upperBound - range.lowerBound
            let stops = Array(stride(from: range.lowerBound, through: range.upperBound, by: step))
            ForEach(stops, id: \.self) { stop in
                Rectangle()
                    .fill(m.tick.color.opacity(m.tickOpacity))
                    .frame(width: CGFloat(m.tickWidth), height: CGFloat(m.trackHeight))
                    .offset(x: inset + travel * CGFloat((stop - range.lowerBound) / span) - CGFloat(m.tickWidth) / 2)
            }
        }
    }

    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        return span > 0 ? min(1, max(0, (level - range.lowerBound) / span)) : 0
    }

    private func snapped(_ value: Double) -> Double {
        guard let step, step > 0 else { return value }
        let stops = ((value - range.lowerBound) / step).rounded()
        return min(range.upperBound, range.lowerBound + stops * step)
    }
}
