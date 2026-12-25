import SwiftUI
import UIKit

/// The pieces the Rooms, Light and Voice screens share (docs/glow-mockup Rooms/Light/Voice.dc.html):
/// the large title, the 44-point round button, the search field, the two-way segmented control and
/// the horizontal slider. Sizes come from `GlowTheme.metrics.controls` / `.light`, colours from tokens.

/// A screen's large title on the wallpaper, standing in for the navigation bar's: white, bold, shadowed.
struct GlowTitle: View {
    let key: LocalizedStringKey

    var body: some View {
        Text(key)
            .font(GlowTheme.font(GlowTheme.metrics.controls.titleSize, .bold))
            .wallpaperText()
            .accessibilityAddTraits(.isHeader)
    }
}

/// The look of a round button: a symbol on a raised disc with a thin outline, or (`glass`, for a
/// screen on the wallpaper) a white symbol on a glass circle. Also the label of a `Menu` that must look the same.
struct GlowRoundLabel: View {
    let symbol: String
    var glyph: GlowTheme.Token = .textSecondary
    /// Overrides the controls' glyph size.
    var glyphSize: Double?
    var fillOpacity: Double = 1
    var glass = false
    @Environment(\.isEnabled) private var isEnabled

    private var m: GlowTheme.Metrics.Controls { GlowTheme.metrics.controls }

    var body: some View {
        let face = Image(systemName: symbol)
            .font(GlowTheme.font(glyphSize ?? m.roundGlyph, .semibold))
            .foregroundStyle(glass ? Color.primary : Color.glow(glyph))
            .glowSquare(m.roundSize)
        if glass {
            // Disabled dims the symbol, never the glass (a faded glass no longer reads as glass).
            face.opacity(isEnabled ? 1 : m.disabledOpacity)
                .glowGlass(in: Circle(), interactive: isEnabled).contentShape(Circle())
        } else {
            face
                .background(Color.glow(.raised).opacity(fillOpacity), in: Circle())
                .overlay(Circle().strokeBorder(Color.glow(.raisedBorder), lineWidth: m.roundBorder))
                .contentShape(Circle())
        }
    }
}

/// A round button with a symbol.
struct GlowRoundButton: View {
    let symbol: String
    let label: LocalizedStringKey
    var glyph: GlowTheme.Token = .textSecondary
    var glyphSize: Double?
    var fillOpacity: Double = 1
    var glass = false
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            GlowRoundLabel(symbol: symbol, glyph: glyph, glyphSize: glyphSize, fillOpacity: fillOpacity, glass: glass)
        }
        .accessibilityLabel(Text(label))
        if glass { button.buttonStyle(GlassLabelButtonStyle()) } else { button.buttonStyle(.plain) }
    }
}

/// A search field on the wallpaper: a magnifier and the text on glass, in white.
struct GlowSearchField: View {
    @Binding var text: String
    let prompt: LocalizedStringKey

    private var m: GlowTheme.Metrics.Controls { GlowTheme.metrics.controls }
    var body: some View {
        HStack(spacing: m.searchSpacing) {
            Image(systemName: "magnifyingglass")
                .font(GlowTheme.font(m.searchGlyph, .semibold))
                .foregroundStyle(.glassSubtext)
                .accessibilityHidden(true)
            // The system draws a TextField prompt in its own placeholder colour (a style set on the
            // prompt is ignored), too faint on light glass, so the placeholder is drawn here.
            TextField(prompt, text: $text, prompt: Text(verbatim: ""))
                .glassPlaceholder(prompt, isEmpty: text.isEmpty, opacity: m.placeholderOpacity)
                .font(GlowTheme.font(m.searchTextSize, .regular))
                .foregroundStyle(.primary)
                .submitLabel(.search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .padding(.horizontal, m.searchPadding)
        .glowMinHeight(m.searchHeight)
        .glowGlass(in: RoundedRectangle(cornerRadius: m.searchRadius))
    }
}

/// A segmented control in the Glow look: the chosen option sits in a light pill. On the wallpaper
/// (`glass`) it is a glass capsule whose chosen segment takes the system fill, as the tab bar's does.
struct GlowSegmented<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> LocalizedStringKey
    let label: LocalizedStringKey
    var glass = false

    private var m: GlowTheme.Metrics.Controls { GlowTheme.metrics.controls }

    var body: some View {
        let row = HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button { selection = option } label: {
                    segment(title(option), selected: selected)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        if glass {
            row
                .padding(m.glassSegmentPadding)
                .glowMinHeight(m.segmentHeight)
                .glowGlass(in: Capsule())
                .stateMotion(value: selection)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text(label))
        } else {
            row
                .padding(m.segmentPadding)
                .glowMinHeight(m.segmentHeight)
                .background(Color.glow(.surface), in: RoundedRectangle(cornerRadius: m.segmentRadius))
                .overlay(RoundedRectangle(cornerRadius: m.segmentRadius).strokeBorder(Color.glow(.border), lineWidth: m.borderWidth))
                .stateMotion(value: selection)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text(label))
        }
    }

    @ViewBuilder private func segment(_ text: LocalizedStringKey, selected: Bool) -> some View {
        if glass {
            Text(text)
                .font(GlowTheme.font(m.glassSegmentTextSize, .semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glowGlassFill(in: Capsule(), active: selected)
                .contentShape(Capsule())
        } else {
            Text(text)
                .font(GlowTheme.font(m.segmentTextSize, .heavy))
                .foregroundStyle(Color.glow(selected ? .paper : .textMuted))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(selected ? Color.glow(.paper).opacity(m.segmentSelectedOpacity) : .clear,
                            in: RoundedRectangle(cornerRadius: m.segmentItemRadius))
                .contentShape(RoundedRectangle(cornerRadius: m.segmentItemRadius))
        }
    }
}

/// The light page's slider: a plain track with a round thumb that jumps to the finger (as a range
/// input does). It only edits the bound value; `onBegin` and `onEnd` tell the owner when to stop
/// mirroring state and when to send.
struct GlowSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: LocalizedStringKey
    /// Value units between haptic ticks and the step of an accessibility adjustment.
    let step: Int
    var onBegin: () -> Void = {}
    var onEnd: () -> Void = {}
    /// Another look than the light page's; nil keeps that.
    var look: Look?
    /// A touch the system took away (a scroll) before the finger lifted: nothing is to be sent.
    var onCancel: (() -> Void)?

    /// A slider on glass: a faint track, a fill up to the thumb in a status colour, a paper thumb.
    struct Look {
        let fill: Color
        let trackOpacity: Double
    }

    @GestureState private var touched = false
    @State private var dragging = false
    @State private var lastTick = 0
    private let haptics = UIImpactFeedbackGenerator(style: .light)

    private var m: GlowTheme.Metrics.Light { GlowTheme.metrics.light }

    var body: some View {
        GeometryReader { box in
            let travel = max(box.size.width - m.thumbSize, 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(look.map { Color.primary.opacity($0.trackOpacity) } ?? Color.glow(.control))
                    .frame(height: m.trackHeight)
                if let look {
                    Capsule()
                        .fill(look.fill)
                        .frame(width: travel * fraction + m.thumbSize / 2, height: m.trackHeight)
                }
                Circle()
                    .fill(Color.glow(look == nil ? .text : .paper))
                    .frame(width: m.thumbSize, height: m.thumbSize)
                    .shadow(color: Color.glow(.ink).opacity(m.thumbShadowOpacity),
                            radius: GlowTheme.radius(forBlur: m.thumbShadowBlur), y: m.thumbShadowOffsetY)
                    .offset(x: travel * fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($touched) { _, state, _ in state = true }
                .onChanged { drag in
                    if !dragging {
                        dragging = true
                        lastTick = tick(value)
                        haptics.prepare()
                        onBegin()
                    }
                    let share = min(1, max(0, Double((drag.location.x - m.thumbSize / 2) / travel)))
                    value = range.lowerBound + share * (range.upperBound - range.lowerBound)
                    if tick(value) != lastTick {
                        lastTick = tick(value)
                        haptics.impactOccurred()
                    }
                }
                .onEnded { _ in
                    dragging = false
                    onEnd()
                })
        }
        .frame(height: m.thumbSize)
        .onChange(of: touched) {
            // Still dragging once the touch is gone means `onEnded` never came.
            guard !touched, dragging, let onCancel else { return }
            dragging = false
            onCancel()
        }
        .accessibilityElement()
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text("\(Int(value.rounded()))"))
        .accessibilityAdjustableAction { direction in
            onBegin()
            let moved = value + (direction == .increment ? Double(step) : -Double(step))
            value = min(max(moved, range.lowerBound), range.upperBound)
            onEnd()
        }
    }

    private var fraction: Double {
        let width = range.upperBound - range.lowerBound
        return width > 0 ? min(1, max(0, (value - range.lowerBound) / width)) : 0
    }

    private func tick(_ value: Double) -> Int { Int(value.rounded()) / max(step, 1) }
}

extension View {
    /// Placeholder text for a field on glass, in the primary colour at `opacity`, shown while the
    /// field is empty. Used instead of the system prompt, whose colour is too faint on light glass.
    func glassPlaceholder(_ text: LocalizedStringKey, isEmpty: Bool, opacity: Double) -> some View {
        overlay(alignment: .leading) {
            if isEmpty {
                Text(text)
                    .foregroundStyle(.primary.opacity(opacity))
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}
