import BriturnCloud
import DayNight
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
        /// The iPad: the sidebar's fill and its right edge, and the dimmest text (counts, "All off").
        case sidebar = "GlowSidebar"
        case sidebarBorder = "GlowSidebarBorder"
        case textDim = "GlowTextDim"
        /// The wallpaper behind every screen, top to bottom: the day colours in light appearance, the
        /// night ones in dark. Where each stop sits is `Metrics.Wallpaper`.
        case wallpaperTop = "GlowWallpaperTop"
        case wallpaperMid = "GlowWallpaperMid"
        case wallpaperLow = "GlowWallpaperLow"
        case wallpaperBottom = "GlowWallpaperBottom"
        /// The grey state line of an on tile.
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

    /// The Day hours from the plist; nil when `dayHours` is missing or invalid (follow the system appearance).
    static var dayHours: DayHours? { metrics.dayHours.flatMap { DayHours(dictionary: $0) } }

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

    /// The look's system font at a configured point size, in the configured design (or `design`). It is
    /// a description, not a `Font`: `.font(_:)` on a view turns it into a font that follows the Text
    /// Size setting (see `GlowFontModifier`).
    static func font(_ size: Double, _ weight: Font.Weight = .regular, design: Font.Design? = nil) -> GlowFont {
        GlowFont(size: size, weight: weight, design: design ?? fontDesign)
    }

    // MARK: - Dynamic Type

    /// The text style a configured point size scales like (`typography.textStyles` in the plist).
    static func textStyle(forSize size: Double) -> Font.TextStyle {
        let steps = metrics.typography.textStyles
        let name = (steps.first { size < $0.upTo } ?? steps.last)?.style
        switch name {
        case "largeTitle": return .largeTitle
        case "title": return .title
        case "title2": return .title2
        case "title3": return .title3
        case "headline": return .headline
        case "body": return .body
        case "callout": return .callout
        case "subheadline": return .subheadline
        case "footnote": return .footnote
        case "caption": return .caption
        case "caption2": return .caption2
        default: fatalError("\(metricsResource).plist: unknown text style \(name ?? "(none)")")
        }
    }

    /// A `DynamicTypeSize` by its case name, for the caps and thresholds in the plist.
    static func typeSize(named name: String) -> DynamicTypeSize {
        let all: [String: DynamicTypeSize] = [
            "xSmall": .xSmall, "small": .small, "medium": .medium, "large": .large, "xLarge": .xLarge,
            "xxLarge": .xxLarge, "xxxLarge": .xxxLarge, "accessibility1": .accessibility1,
            "accessibility2": .accessibility2, "accessibility3": .accessibility3,
            "accessibility4": .accessibility4, "accessibility5": .accessibility5,
        ]
        guard let size = all[name] else { fatalError("\(metricsResource).plist: unknown type size \(name)") }
        return size
    }

    /// The largest Text Size every screen follows.
    static var contentCap: DynamicTypeSize { typeSize(named: metrics.typography.contentCap) }
    /// The largest Text Size a tile / card grid follows.
    static var gridCap: DynamicTypeSize { typeSize(named: metrics.typography.gridCap) }
    /// From this Text Size up, a grid has a single column.
    static var singleColumnFrom: DynamicTypeSize { typeSize(named: metrics.typography.singleColumnFrom) }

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

/// A font as the plist describes it: a point size at the default Text Size, a weight and a design.
struct GlowFont {
    let size: Double
    let weight: Font.Weight
    let design: Font.Design
}

/// Applies a `GlowFont` scaled to the Text Size. `@ScaledMetric` reads the view's own `dynamicTypeSize`
/// environment value, so it updates live when the user changes Text Size and honours a
/// `.dynamicTypeSize(...cap)` set above it (Apple: ScaledMetric, "relativeTo" a text style).
private struct GlowFontModifier: ViewModifier {
    let font: GlowFont
    @ScaledMetric private var scaled: CGFloat

    init(_ font: GlowFont) {
        self.font = font
        _scaled = ScaledMetric(wrappedValue: CGFloat(font.size), relativeTo: GlowTheme.textStyle(forSize: font.size))
    }

    func body(content: Content) -> some View {
        content.font(.system(size: scaled, weight: font.weight, design: font.design))
    }
}

/// A square box that grows with the Text Size, like the glyph or words it holds.
private struct GlowSquareModifier: ViewModifier {
    @ScaledMetric private var side: CGFloat

    init(_ side: Double) {
        _side = ScaledMetric(wrappedValue: CGFloat(side), relativeTo: GlowTheme.textStyle(forSize: side))
    }

    func body(content: Content) -> some View {
        content.frame(width: side, height: side)
    }
}

/// A minimum height that grows with the Text Size, for a control whose words may wrap.
private struct GlowMinHeightModifier: ViewModifier {
    @ScaledMetric private var height: CGFloat
    let alignment: Alignment

    init(_ height: Double, alignment: Alignment) {
        self.alignment = alignment
        _height = ScaledMetric(wrappedValue: CGFloat(height), relativeTo: GlowTheme.textStyle(forSize: height))
    }

    func body(content: Content) -> some View {
        content.frame(minHeight: height, alignment: alignment)
    }
}

extension View {
    /// A Glow font that follows the Text Size setting.
    func font(_ glowFont: GlowFont) -> some View { modifier(GlowFontModifier(glowFont)) }

    /// A `side` x `side` box (at the default Text Size) that scales with the Text Size.
    func glowSquare(_ side: Double) -> some View { modifier(GlowSquareModifier(side)) }

    /// At least `height` tall (at the default Text Size), growing with the Text Size and with the words.
    func glowMinHeight(_ height: Double, alignment: Alignment = .center) -> some View {
        modifier(GlowMinHeightModifier(height, alignment: alignment))
    }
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
            .dynamicTypeSize(...GlowTheme.contentCap)
    }

    /// Animates changes of `value` per the theme's state-animation setting.
    func stateMotion<Value: Equatable>(value: Value) -> some View {
        modifier(StateMotion(value: value))
    }
}
