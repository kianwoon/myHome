import Foundation

/// A colour for display: red, green and blue as fractions 0...1. The UI layer turns
/// it into a platform colour; the maths lives here so `swift test` covers it.
public struct BriturnRGB: Sendable, Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double

    /// Components are held to 0...1.
    public init(red: Double, green: Double, blue: Double) {
        self.red = Self.held(red)
        self.green = Self.held(green)
        self.blue = Self.held(blue)
    }

    /// From channel bytes (0...`BriturnControlRange.channelMax`).
    public init(bytes: BriturnColour.RGB) {
        let top = Double(BriturnControlRange.channelMax)
        self.init(red: Double(bytes.red) / top, green: Double(bytes.green) / top, blue: Double(bytes.blue) / top)
    }

    private static func held(_ value: Double) -> Double { min(1, max(0, value)) }

    /// The colour `fraction` of the way from `self` (0) to `other` (1); fraction is held to 0...1.
    public func mixed(with other: BriturnRGB, fraction: Double) -> BriturnRGB {
        let t = Self.held(fraction)
        return BriturnRGB(red: red + (other.red - red) * t,
                          green: green + (other.green - green) * t,
                          blue: blue + (other.blue - blue) * t)
    }

    /// Channel-wise average of `colours`; nil for an empty list. Used for a light group.
    public static func average(_ colours: [BriturnRGB]) -> BriturnRGB? {
        guard !colours.isEmpty else { return nil }
        let count = Double(colours.count)
        return BriturnRGB(red: colours.map(\.red).reduce(0, +) / count,
                          green: colours.map(\.green).reduce(0, +) / count,
                          blue: colours.map(\.blue).reduce(0, +) / count)
    }

    /// The white a colour-temperature percent (`BriturnControlRange.cct`: 0 warm, 100 cool)
    /// shows as, between the `warm` and `cool` endpoints.
    public static func white(cct: Int, warm: BriturnRGB, cool: BriturnRGB) -> BriturnRGB {
        let span = BriturnControlRange.cct
        let width = Double(span.upperBound - span.lowerBound)
        let fraction = width > 0 ? Double(cct - span.lowerBound) / width : 0
        return warm.mixed(with: cool, fraction: fraction)
    }

    // MARK: - Contrast (WCAG 2.x)

    /// sRGB transfer-curve constants and luminance weights from the WCAG definition of relative luminance.
    private enum Wcag {
        static let linearCutoff = 0.04045
        static let linearDivisor = 12.92
        static let gammaOffset = 0.055
        static let gammaScale = 1.055
        static let gamma = 2.4
        static let weights = (red: 0.2126, green: 0.7152, blue: 0.0722)
        /// Added to both luminances in a contrast ratio.
        static let flare = 0.05
    }

    private static func linear(_ component: Double) -> Double {
        component <= Wcag.linearCutoff
            ? component / Wcag.linearDivisor
            : pow((component + Wcag.gammaOffset) / Wcag.gammaScale, Wcag.gamma)
    }

    /// WCAG relative luminance: 0 black ... 1 white.
    public var relativeLuminance: Double {
        Wcag.weights.red * Self.linear(red) + Wcag.weights.green * Self.linear(green)
            + Wcag.weights.blue * Self.linear(blue)
    }

    /// Contrast ratio of white text on this colour.
    public var whiteContrast: Double { (1 + Wcag.flare) / (relativeLuminance + Wcag.flare) }

    /// Contrast ratio of black text on this colour.
    public var blackContrast: Double { (relativeLuminance + Wcag.flare) / Wcag.flare }

    /// True when white text reads better on this colour than black (the higher contrast
    /// wins; there is no fixed luminance threshold).
    public var prefersWhiteForeground: Bool { whiteContrast > blackContrast }
}

extension BriturnState {
    /// The colour the bulb really shows, or nil when it is off or unlit. A colour mode
    /// reports its channels scaled by brightness, so they are divided by their peak (a dim
    /// red shows as full red, not near-black). White mode (no rgb, white channels lit)
    /// blends `warm` to `cool` by the share of the cool channel.
    public func displayColour(warm: BriturnRGB, cool coolWhite: BriturnRGB) -> BriturnRGB? {
        guard on else { return nil }
        if hasColour {
            let peak = Double(max(r, g, b))
            return BriturnRGB(red: Double(r) / peak, green: Double(g) / peak, blue: Double(b) / peak)
        }
        guard whiteLevel > 0, w + cool > 0 else { return nil }
        return warm.mixed(with: coolWhite, fraction: Double(cool) / Double(w + cool))
    }
}
