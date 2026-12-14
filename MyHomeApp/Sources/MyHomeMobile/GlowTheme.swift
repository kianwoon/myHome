import BriturnCloud
import SwiftUI
import UIKit

/// The "Glow" look of the app (docs/glow-mockup): colours from the `Glow` asset-catalog folder,
/// numbers from the bundled `GlowTheme.plist`. Nothing about the look is a literal in a view.
enum GlowTheme {
    /// One case per colour set in `Assets.xcassets/Glow`; the raw value is the asset name.
    enum Token: String, CaseIterable {
        case background = "GlowBackground"
        case surface = "GlowSurface"
        case border = "GlowBorder"
        case raised = "GlowRaised"
        case raisedBorder = "GlowRaisedBorder"
        case text = "GlowText"
        case textSecondary = "GlowTextSecondary"
        case textMuted = "GlowTextMuted"
        case control = "GlowControl"
        case controlGlyph = "GlowControlGlyph"
        case onFill = "GlowOnFill"
        case onText = "GlowOnText"
        case onSubtext = "GlowOnSubtext"
        case litText = "GlowLitText"
        case dangerFill = "GlowDangerFill"
        case dangerText = "GlowDangerText"
        case warnFill = "GlowWarnFill"
        case warnText = "GlowWarnText"
        case dashed = "GlowDashed"
        case segmentOff = "GlowSegmentOff"
        case barFill = "GlowBarFill"
        /// Pure white and black: the ends light colours are mixed toward and the tint of overlays.
        case paper = "GlowPaper"
        case ink = "GlowInk"
        /// A room card with something on: its fill and border.
        case cardOn = "GlowCardOn"
        case cardOnBorder = "GlowCardOnBorder"
        /// The light page's lamp outline, the ink on a lit lamp, and an idle (off) glyph.
        case lampBorder = "GlowLampBorder"
        case litInk = "GlowLitInk"
        case iconIdle = "GlowIconIdle"
        /// A request bubble on the Voice tab and the send button.
        case bubble = "GlowBubble"
        /// The mid and edge stops of the Voice orb's sphere gradient (the highlight is `paper`).
        case orbMid = "GlowOrbMid"
        case orbEdge = "GlowOrbEdge"
        /// The iPad: the sidebar's fill and its right edge, the dimmest text (counts, "All off"), the
        /// panels (On now, an idle room card) with their edge, and the off look of a device row in a
        /// room card with its dot.
        case sidebar = "GlowSidebar"
        case sidebarBorder = "GlowSidebarBorder"
        case textDim = "GlowTextDim"
        case panel = "GlowPanel"
        case panelBorder = "GlowPanelBorder"
        case rowOff = "GlowRowOff"
        case rowDot = "GlowRowDot"
        /// The wallpaper behind every screen, top to bottom: the day colours in light appearance, the
        /// night ones in dark. Where each stop sits is `Metrics.Wallpaper`.
        case wallpaperTop = "GlowWallpaperTop"
        case wallpaperMid = "GlowWallpaperMid"
        case wallpaperLow = "GlowWallpaperLow"
        case wallpaperBottom = "GlowWallpaperBottom"
        /// The dark tint every glass shape carries so white text on it reads over the light wallpaper
        /// (its strength is `Metrics.Glass.tintOpacity`), and the grey state line of an on tile.
        case glassTint = "GlowGlassTint"
        case tileSubtext = "GlowTileSubtext"
    }

    static let metricsResource = "GlowTheme"

    /// The bundled metrics. A missing or unreadable file is a build mistake, so it stops the app at once.
    static let metrics: Metrics = {
        guard let url = Bundle.main.url(forResource: metricsResource, withExtension: "plist") else {
            fatalError("\(metricsResource).plist is missing from the app bundle")
        }
        do {
            return try Metrics.decode(plist: Data(contentsOf: url))
        } catch {
            fatalError("\(metricsResource).plist is unreadable: \(error)")
        }
    }()

    static func color(_ token: Token) -> Color { Color(token.rawValue) }

    /// The look's font design (`fontDesign` in the plist): what `.fontDesign(_:)` takes on a screen's root.
    static var fontDesign: Font.Design {
        switch metrics.fontDesign {
        case .default: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        case .monospaced: return .monospaced
        }
    }

    /// The look's system font at a configured point size, in the configured design.
    static func font(_ size: Double, _ weight: Font.Weight) -> Font {
        .system(size: CGFloat(size), weight: weight, design: fontDesign)
    }

    /// A token as the colour maths' type, for mixing a light's colour toward white or black.
    static func rgb(_ token: Token) -> BriturnRGB {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(named: token.rawValue)?.getRed(&red, green: &green, blue: &blue, alpha: nil)
        return BriturnRGB(red: Double(red), green: Double(green), blue: Double(blue))
    }

    /// A CSS blur is twice SwiftUI's blur / shadow radius (the CSS value is the whole Gaussian width).
    static func radius(forBlur blur: Double) -> CGFloat { CGFloat(blur / cssBlurPerRadius) }
    private static let cssBlurPerRadius = 2.0

    // MARK: - Words

    /// The greeting's `Localizable.xcstrings` key for an hour of the day.
    static func greetingKey(hour: Int, _ greeting: Metrics.Greeting = metrics.greeting) -> String {
        if hour >= greeting.eveningStartHour || hour < greeting.morningStartHour { return "home.greeting.evening" }
        return hour >= greeting.afternoonStartHour ? "home.greeting.afternoon" : "home.greeting.morning"
    }

    /// The name of a bucket for `value`: the first whose `upTo` is above it, else the last.
    static func bucketName(_ value: Double, in buckets: [Metrics.Bucket]) -> String? {
        let bucket = buckets.first { value < $0.upTo } ?? buckets.last
        return bucket.map { NSLocalizedString($0.name, comment: "") }
    }

    /// "Warm white" ... "Cool white" for a white light, from its warm/cool channel mix.
    static func whiteName(coolShare: Double, _ names: Metrics.ColourNames = metrics.colourNames) -> String? {
        let span = BriturnControlRange.cct
        let value = Double(span.lowerBound) + coolShare * Double(span.upperBound - span.lowerBound)
        return bucketName(value, in: names.whites)
    }

    /// "Red" ... "Pink" for a colour light, from the hue of its channels.
    static func hueName(red: Double, green: Double, blue: Double, _ names: Metrics.ColourNames = metrics.colourNames) -> String? {
        let top = max(red, green, blue)
        let spread = top - min(red, green, blue)
        guard spread > 0 else { return nil }
        let sector: Double
        if top == red {
            sector = ((green - blue) / spread).truncatingRemainder(dividingBy: Self.sectors)
        } else if top == green {
            sector = (blue - red) / spread + Self.greenSector
        } else {
            sector = (red - green) / spread + Self.blueSector
        }
        let degrees = (sector * Self.degreesPerSector + Self.fullTurn).truncatingRemainder(dividingBy: Self.fullTurn)
        return bucketName(degrees, in: names.hues)
    }

    /// Geometry of the HSV hue circle: six 60-degree sectors, green's centred on 2 and blue's on 4.
    private static let sectors = 6.0
    private static let greenSector = 2.0
    private static let blueSector = 4.0
    private static let degreesPerSector = 60.0
    private static let fullTurn = 360.0
}

extension Color {
    /// A Glow palette colour.
    static func glow(_ token: GlowTheme.Token) -> Color { GlowTheme.color(token) }
}

extension BriturnRGB {
    /// As a SwiftUI colour.
    var swiftUI: Color { LightTint.color(self) }
}

/// Animates a view when `value` (a real state: on/off, a light's colour) changes, over the theme's
/// state-animation seconds. Never animates on its own, and not at all with Reduce Motion.
private struct StateMotion<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .easeInOut(duration: GlowTheme.metrics.screen.stateAnimationSeconds), value: value)
    }
}

extension View {
    /// The wallpaper behind a screen's scrolling content: put it on the root view inside a
    /// navigation stack, whose own opaque background would otherwise cover one set outside it.
    func glowScreen() -> some View {
        scrollContentBackground(.hidden)
            .background { GlowWallpaper() }
    }

    /// Animates changes of `value` per the theme's state-animation setting.
    func stateMotion<Value: Equatable>(value: Value) -> some View {
        modifier(StateMotion(value: value))
    }
}
