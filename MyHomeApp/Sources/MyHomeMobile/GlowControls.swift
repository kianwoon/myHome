import SwiftUI
import UIKit

/// The pieces the Rooms, Light and Voice screens share (docs/glow-mockup Rooms/Light/Voice.dc.html):
/// the large title, the 44-point round button, the search field, the two-way segmented control and
/// the horizontal slider. Sizes come from `GlowTheme.metrics.controls` / `.light`, colours from tokens.

/// A screen's large title, standing in for the navigation bar's.
struct GlowTitle: View {
    let key: LocalizedStringKey

    var body: some View {
        Text(key)
            .font(GlowTheme.font(GlowTheme.metrics.controls.titleSize, .heavy))
            .foregroundStyle(Color.glow(.text))
            .accessibilityAddTraits(.isHeader)
    }
}

/// The look of a round button: a symbol on a raised disc with a thin outline. Also the label of a
/// `Menu` that must look the same.
struct GlowRoundLabel: View {
    let symbol: String
    var glyph: GlowTheme.Token = .textSecondary
    /// Overrides the controls' glyph size.
    var glyphSize: Double?
    var fillOpacity: Double = 1

    private var m: GlowTheme.Metrics.Controls { GlowTheme.metrics.controls }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: glyphSize ?? m.roundGlyph, weight: .semibold))
            .foregroundStyle(Color.glow(glyph))
            .frame(width: m.roundSize, height: m.roundSize)
            .background(Color.glow(.raised).opacity(fillOpacity), in: Circle())
            .overlay(Circle().strokeBorder(Color.glow(.raisedBorder), lineWidth: m.roundBorder))
            .contentShape(Circle())
    }
}

/// A round button with a symbol.
struct GlowRoundButton: View {
    let symbol: String
    let label: LocalizedStringKey
    var glyph: GlowTheme.Token = .textSecondary
    var glyphSize: Double?
    var fillOpacity: Double = 1
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            GlowRoundLabel(symbol: symbol, glyph: glyph, glyphSize: glyphSize, fillOpacity: fillOpacity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}

/// A search field: a magnifier and the text over a surface with a thin outline.
struct GlowSearchField: View {
    @Binding var text: String
    let prompt: LocalizedStringKey

    private var m: GlowTheme.Metrics.Controls { GlowTheme.metrics.controls }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.searchRadius) }

    var body: some View {
        HStack(spacing: m.searchSpacing) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: m.searchGlyph, weight: .semibold))
                .foregroundStyle(Color.glow(.textMuted))
                .accessibilityHidden(true)
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(Color.glow(.textMuted)))
                .font(GlowTheme.font(m.searchTextSize, .regular))
                .foregroundStyle(Color.glow(.text))
                .submitLabel(.search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .padding(.horizontal, m.searchPadding)
        .frame(height: m.searchHeight)
        .background(Color.glow(.surface), in: shape)
        .overlay(shape.strokeBorder(Color.glow(.border), lineWidth: m.borderWidth))
    }
}

/// A segmented control in the Glow look: the chosen option sits in a light pill.
struct GlowSegmented<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> LocalizedStringKey
    let label: LocalizedStringKey

    private var m: GlowTheme.Metrics.Controls { GlowTheme.metrics.controls }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button { selection = option } label: {
                    Text(title(option))
                        .font(GlowTheme.font(m.segmentTextSize, .heavy))
                        .foregroundStyle(Color.glow(selected ? .paper : .textMuted))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(selected ? Color.glow(.paper).opacity(m.segmentSelectedOpacity) : .clear,
                                    in: RoundedRectangle(cornerRadius: m.segmentItemRadius))
                        .contentShape(RoundedRectangle(cornerRadius: m.segmentItemRadius))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(m.segmentPadding)
        .frame(height: m.segmentHeight)
        .background(Color.glow(.surface), in: RoundedRectangle(cornerRadius: m.segmentRadius))
        .overlay(RoundedRectangle(cornerRadius: m.segmentRadius).strokeBorder(Color.glow(.border), lineWidth: m.borderWidth))
        .stateMotion(value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(label))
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

    @State private var dragging = false
    @State private var lastTick = 0
    private let haptics = UIImpactFeedbackGenerator(style: .light)

    private var m: GlowTheme.Metrics.Light { GlowTheme.metrics.light }

    var body: some View {
        GeometryReader { box in
            let travel = max(box.size.width - m.thumbSize, 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.glow(.control))
                    .frame(height: m.trackHeight)
                Circle()
                    .fill(Color.glow(.text))
                    .frame(width: m.thumbSize, height: m.thumbSize)
                    .shadow(color: Color.glow(.ink).opacity(m.thumbShadowOpacity),
                            radius: GlowTheme.radius(forBlur: m.thumbShadowBlur), y: m.thumbShadowOffsetY)
                    .offset(x: travel * fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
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
