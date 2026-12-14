import BriturnCloud
import SwiftUI

/// The big lamp of the light page (docs/glow-mockup/Light.dc.html): a tall rounded pill that fills
/// from the bottom to the light's brightness in the light's colour and glows under itself. A tap
/// switches the light; the brightness is set with the slider below it.
struct LightLamp: View {
    let tint: Color
    let isOn: Bool
    /// Brightness percent, 0...100.
    let level: Double
    let action: () -> Void

    private var m: GlowTheme.Metrics.Light { GlowTheme.metrics.light }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.lampRadius) }
    private var fraction: Double {
        let top = Double(BriturnControlRange.percent.upperBound)
        return isOn ? min(1, max(0, level / top)) : 0
    }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottom) {
                Color.glow(.barFill)
                GeometryReader { lamp in
                    LinearGradient(colors: [tint, tint.opacity(m.lampFillEndOpacity)], startPoint: .top, endPoint: .bottom)
                        .frame(height: lamp.size.height * fraction)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                Image(systemName: "sun.max")
                    // Deliberately fixed: the lamp is a fixed-size picture of a bulb and its sun sits inside it.
                    .font(.system(size: m.lampIconSize, weight: .semibold))
                    .foregroundStyle(Color.glow(isOn && level > m.lampIconMinLevel ? .litInk : .iconIdle))
                    .padding(.bottom, m.lampIconBottom)
            }
            .frame(width: m.lampWidth, height: m.lampHeight)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.glow(.lampBorder), lineWidth: m.lampBorder))
            .background { glow }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .stateMotion(value: isOn)
        .stateMotion(value: tint)
    }

    /// The glow under the lamp (a CSS shadow with a negative spread: the shape pulled in, blurred, moved down).
    @ViewBuilder private var glow: some View {
        if isOn {
            shape
                .fill(tint)
                .padding(-m.lampShadowSpread)
                .blur(radius: GlowTheme.radius(forBlur: m.lampShadowBlur))
                .offset(y: m.lampShadowOffsetY)
                .accessibilityHidden(true)
        }
    }
}

/// One of the page's colour presets: a white at a colour temperature, or a colour by hue and saturation.
struct LightSwatch: Identifiable {
    enum Kind {
        /// Colour-temperature percent, 0 warm ... 100 cool.
        case white(Int)
        /// Hue as a turn (0..<1) and saturation (0...1), as the colour wheel reports them.
        case colour(hue: Double, saturation: Double)
    }

    let kind: Kind
    /// What the light shows for this preset.
    let rgb: BriturnRGB
    let name: String
    let id: String

    /// The presets the light supports: its whites (when the warm and cool ends are known), then its colours.
    static func presets(white: Bool, colour: Bool, _ metrics: GlowTheme.Metrics.Light = GlowTheme.metrics.light) -> [LightSwatch] {
        var swatches: [LightSwatch] = []
        if white, let ends = LightTint.endpoints {
            for temperature in metrics.whiteTemperatures {
                let rgb = BriturnRGB.white(cct: temperature, warm: ends.warm, cool: ends.cool)
                let name = GlowTheme.whiteName(coolShare: Double(temperature) / Double(BriturnControlRange.cct.upperBound)) ?? ""
                swatches.append(LightSwatch(kind: .white(temperature), rgb: rgb, name: name, id: "white.\(temperature)"))
            }
        }
        if colour {
            for preset in metrics.colours {
                let rgb = BriturnRGB(bytes: BriturnColour.rgb(hue: preset.hue, saturation: preset.saturation))
                let name = NSLocalizedString(preset.name, comment: "")
                swatches.append(LightSwatch(kind: .colour(hue: preset.hue, saturation: preset.saturation), rgb: rgb,
                                            name: name, id: "colour.\(preset.hue).\(preset.saturation)"))
            }
        }
        return swatches
    }

    /// Whether the light's current value is this preset: the same temperature while in white, or the
    /// same hue and saturation (hue wraps round) while in colour.
    func matches(white: Bool, cct: Double, hue: Double, saturation: Double,
                 _ metrics: GlowTheme.Metrics.Light = GlowTheme.metrics.light) -> Bool {
        switch kind {
        case .white(let temperature):
            return white && abs(cct - Double(temperature)) <= metrics.temperatureTolerance
        case .colour(let presetHue, let presetSaturation):
            guard !white else { return false }
            let gap = abs(hue - presetHue)
            return min(gap, 1 - gap) <= metrics.hueTolerance && abs(saturation - presetSaturation) <= metrics.saturationTolerance
        }
    }
}

/// The "White and colour" row: a heading over a row of round swatches, the chosen one ringed.
struct LightSwatchRow: View {
    let swatches: [LightSwatch]
    let isChosen: (LightSwatch) -> Bool
    let pick: (LightSwatch) -> Void

    private var m: GlowTheme.Metrics.Light { GlowTheme.metrics.light }

    var body: some View {
        VStack(alignment: .leading, spacing: m.swatchRowSpacing) {
            Text("light.swatches")
                .font(GlowTheme.font(m.swatchTitleSize, .heavy))
                .foregroundStyle(Color.glow(.textSecondary))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 0) {
                ForEach(Array(swatches.enumerated()), id: \.element.id) { index, swatch in
                    if index > 0 { Spacer(minLength: 0) }
                    swatchButton(swatch)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func swatchButton(_ swatch: LightSwatch) -> some View {
        let chosen = isChosen(swatch)
        let colour = swatch.rgb.swiftUI
        return Button { pick(swatch) } label: {
            Circle()
                .fill(colour)
                .frame(width: m.swatchSize, height: m.swatchSize)
                .background {
                    // A ring in the swatch's colour held off from it by a gap in the page's colour.
                    if chosen {
                        Circle().fill(colour).padding(-(m.ringGap + m.ringWidth))
                        Circle().fill(Color.glow(.background)).padding(-m.ringGap)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(swatch.name))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .stateMotion(value: chosen)
    }
}
