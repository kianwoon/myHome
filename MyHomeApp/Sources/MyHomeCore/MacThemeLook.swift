// baseline-guard:allow new source file, no prior baseline
// The iPad "Option A" look as data: the `Glow` dictionary of MacTheme.plist, parsed. No SwiftUI here, so
// MacThemeTests can compare every value with its iPhone/iPad source.
import BriturnCloud
import Foundation

/// The system colour names a `typeColours` value may use: the same table as the iPhone/iPad
/// `GlowTheme.systemColour(named:)`; the Mac app turns a case into a SwiftUI colour.
public enum MacColourName: String, CaseIterable, Sendable {
    case red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown, gray
}

public struct MacGlowLook: Decodable, Sendable {
    public struct Channels: Decodable, Sendable {
        public let r: Double
        public let g: Double
        public let b: Double
        public var rgb: BriturnRGB { BriturnRGB(red: r, green: g, blue: b) }
    }
    public struct Wallpaper: Decodable, Sendable {
        public let light: [Channels]
        public let dark: [Channels]
        public let lightStops: [Double]
        public let darkStops: [Double]
        /// How the choice is stored, and where the pictures are (`MacWallpaper.swift`): the same words as
        /// the iPhone and iPad's GlowTheme.plist.
        public let choiceDefaultsKey: String
        public let dayNightChoice: String
        public let photoChoice: String
        public let appleChoicePrefix: String
        public let appleFolder: String
        public let appleManifest: String
        public let photoFileName: String
        /// Limits of a stored photo and of the bundled Apple pictures (longer side, in pixels).
        public let photoMaxPixels: Int
        public let photoJPEGQuality: Double
        /// The dark layer over a picture, so the light words on it stay readable. By Day it is stronger
        /// than the iPad's: the Mac has small words straight on the picture.
        public let photoDayScrimOpacity: Double
        public let photoNightScrimOpacity: Double
    }
    /// The Settings > Wallpaper cards, in points.
    public struct WallpaperPicker: Decodable, Sendable {
        public let columns: Int
        public let spacing: Double
        public let previewAspect: Double
        public let radius: Double
        public let nameSize: Double
        public let detailSize: Double
        public let textSpacing: Double
        public let outlineWidth: Double
        public let outlineGap: Double
        public let badgeSize: Double
        public let badgeGlyph: Double
        public let badgeInset: Double
        public let dashWidth: Double
        public let dashLength: Double
        public let placeholderGlyph: Double
    }
    public struct Glass: Decodable, Sendable {
        public let dimmedOpacity: Double
        public let subtextOpacity: Double
        /// Secondary words on glass (a tile's state line), as on the iPhone and iPad.
        public let glassSubtextOpacity: Double
        public let textShadowOpacity: Double
        public let textShadowBlur: Double
        public let textShadowOffsetY: Double
        public let borderOpacity: Double
        public let borderWidth: Double
    }
    public struct Tile: Decodable, Sendable {
        /// The Mac's fixed tile size and the gap between tiles (the iPad's tile, as on the design boards).
        public let width: Double
        public let height: Double
        public let spacing: Double
        public let radius: Double
        public let onFillOpacity: Double
        public let onShadowOpacity: Double
        public let onShadowBlur: Double
        public let onShadowOffsetY: Double
        /// The light stripe along the leading edge of a tile that is on: its width, its inset from the
        /// tile's edge and from top and bottom, and the extra leading room every tile keeps for it (so
        /// the words never move when the item switches).
        public let stripeWidth: Double
        public let stripeInset: Double
        public let stripeVerticalInset: Double
        public let stripeGap: Double
        /// The stripe's glow (blur, and its opacity by Night and by Day), the thin dark edge that keeps
        /// a pale stripe visible on Day's light glass.
        public let stripeGlowBlur: Double
        public let stripeGlowNightOpacity: Double
        public let stripeGlowDayOpacity: Double
        public let stripeEdgeDayOpacity: Double
        public let stripeEdgeWidth: Double
    }
    public struct SceneCard: Decodable, Sendable {
        public let padding: Double
        public let contentSpacing: Double
        /// The progress row (`HomeSegmentProgress`), as on iOS.
        public let progressSpacing: Double
        public let progressHeight: Double
        public let progressRadius: Double
        public let progressRestOpacity: Double
        public let nameSize: Double
        public let detailSize: Double
        public let capsuleHeight: Double
        public let capsulePadding: Double
        public let capsuleTextSize: Double
    }
    public struct TypeColour: Decodable, Sendable {
        public let minContrast: Double
        public let darkenStep: Double
        public let fallbackName: String
    }

    public let wallpaper: Wallpaper
    public let wallpaperPicker: WallpaperPicker
    public let glass: Glass
    public let tile: Tile
    public let sceneCard: SceneCard
    public let tileSubtext: Channels
    /// The on tile's fill and its text (iOS GlowPaper / GlowInk).
    public let paper: Channels
    public let ink: Channels
    /// Red state words of an item that cannot be reached, per appearance (iOS GlowDangerText).
    public struct Danger: Decodable, Sendable {
        public let light: Channels
        public let dark: Channels
    }
    public let dangerText: Danger
    /// The Mac sidebar's tint over the wallpaper (design boards), a little darker at night.
    public struct SidebarTint: Decodable, Sendable {
        public let r: Double
        public let g: Double
        public let b: Double
        public let dayOpacity: Double
        public let nightOpacity: Double
        /// A lighter tint for a working area on the wallpaper (the scene editor).
        public let editorDayOpacity: Double
        public let editorNightOpacity: Double
        public var rgb: BriturnRGB { BriturnRGB(red: r, green: g, blue: b) }
    }
    public let sidebarTint: SidebarTint
    /// The Mac tile's inner layout (design boards), in points; `litIconWell` is an opacity.
    public struct MacTile: Decodable, Sendable {
        public let horizontalPadding: Double
        public let verticalPadding: Double
        public let iconSize: Double
        public let glyphSize: Double
        public let nameSize: Double
        public let nameTop: Double
        public let stateSize: Double
        public let stateTop: Double
        public let stateSpacing: Double
        public let readoutWidth: Double
        public let readoutGap: Double
        public let selectionWidth: Double
        public let litIconWell: Double
        /// A group's light slider in the details panel, and a light's slider in a row.
        public let memberSliderWidth: Double
        public let rowSliderWidth: Double
    }
    public let macTile: MacTile
    /// The "Brightness" bar of the lights that are on (points, seconds).
    public struct LitBar: Decodable, Sendable {
        /// How many tiles wide the bar is, with the gaps between them.
        public let tileColumns: Int
        public let spacing: Double
        /// The fixed column of the two lines of words, so the slider does not move when they change.
        public let wordsWidth: Double
        public let textSpacing: Double
        public let spinnerSpacing: Double
        public let fadeSeconds: Double
        /// How long "didn't respond" stays up when nothing else replaces it.
        public let failureSeconds: Double
        /// The progress row's distance from the bar's bottom edge, the shortest a send is shown for,
        /// and how long the full row stays after it.
        public let progressInset: Double
        public let progressMinSeconds: Double
        public let progressHoldSeconds: Double
    }
    public let litBar: LitBar
    /// The details panel's column widths, and the rounding allowed when deciding the page is back
    /// to its width after the panel closes (points).
    public struct MacPanel: Decodable, Sendable {
        public let minWidth: Double
        public let idealWidth: Double
        public let maxWidth: Double
        public let settleTolerance: Double
        /// Seconds to wait for AppKit's close animation to bring the window's minimum width down
        /// before the window is put back at once.
        public let closeTimeout: Double
        /// The Scheduler list's widest column, so a row's switch stays near its words.
        public let schedulerMaxWidth: Double
    }
    public let macPanel: MacPanel
    /// The voice pop-up's Liquid Glass corner radius (points).
    public struct MacHUD: Decodable, Sendable {
        public let radius: Double
    }
    public let macHUD: MacHUD
    /// The tile's inline slider (design board "Device tiles"): a thin track and a paper thumb. On an
    /// off (glass) tile the track and fill are paper at Night and ink by Day at these opacities; on
    /// a lit tile the track is `onTrack` and the fill the item's own colour.
    public struct MacSlider: Decodable, Sendable {
        public let trackHeight: Double
        public let thumbSize: Double
        public let thumbShadowOpacity: Double
        public let thumbShadowBlur: Double
        public let thumbShadowOffsetY: Double
        public let offTrackOpacity: Double
        public let offFillNightOpacity: Double
        public let offFillDayOpacity: Double
        public let onTrack: Channels
        public let tick: Channels
        public let tickOpacity: Double
        public let tickWidth: Double
    }
    public let macSlider: MacSlider
    /// The Settings window's slider rows: the slider column and the value column to its right share
    /// one width on every tab, so every slider starts at the same x (points).
    public struct Settings: Decodable, Sendable {
        public let sliderWidth: Double
        public let valueWidth: Double
        /// Gap between a row's icon, text, value and control.
        public let rowSpacing: Double
        /// Gap between a caption line's icon and its words.
        public let captionSpacing: Double
    }
    public let settings: Settings
    /// The tile's row of action buttons (curtain Open, Close, Stop; board `.seg`): one full-width
    /// bar of equal cells. Lit tile: `onFill` under ink words; off tile: paper at these opacities,
    /// ink words by Day, paper words at Night. A pressed cell takes the words' colour at `pressedOpacity`.
    public struct MacSegment: Decodable, Sendable {
        public let height: Double
        public let padding: Double
        public let gap: Double
        public let outerRadius: Double
        public let innerRadius: Double
        public let fontSize: Double
        public let onFill: Channels
        public let offFillDayOpacity: Double
        public let offFillNightOpacity: Double
        public let pressedOpacity: Double
    }
    public let macSegment: MacSegment
    public let typeColour: TypeColour
    public let typeColours: [String: String]

    /// A CSS blur is twice SwiftUI's blur / shadow radius (as on iOS `GlowTheme.radius(forBlur:)`).
    public static func radius(forBlur blur: Double) -> Double { blur / 2 }

    /// The colour name for a device kind (a `DeviceKind` raw value), else the fallback's.
    public func colourName(forKind kind: String) -> MacColourName {
        if let name = typeColours[kind].flatMap(MacColourName.init(rawValue:)) { return name }
        return MacColourName(rawValue: typeColour.fallbackName) ?? .gray
    }

    /// `colour` as it reads on the white tile: itself when its contrast against white is at least
    /// `minContrast`, else darkened toward black in `darkenStep` fractions (iOS `GlowTheme.legible`).
    public func legible(_ colour: BriturnRGB) -> BriturnRGB {
        guard typeColour.darkenStep > 0 else { return colour }
        let black = BriturnRGB(red: 0, green: 0, blue: 0)
        var darkened = colour
        var fraction = 0.0
        while darkened.whiteContrast < typeColour.minContrast && fraction < 1 {
            fraction = min(1, fraction + typeColour.darkenStep)
            darkened = colour.mixed(with: black, fraction: fraction)
        }
        return darkened
    }

    /// Parses the `Glow` dictionary of a MacTheme plist; nil when it is missing, incomplete, or has a
    /// value out of range (the Mac then keeps the system look).
    public static func parse(from data: Data) -> MacGlowLook? {
        struct Root: Decodable { let Glow: MacGlowLook }
        guard let look = (try? PropertyListDecoder().decode(Root.self, from: data))?.Glow, look.isValid else { return nil }
        return look
    }

    private var isValid: Bool {
        let colours = wallpaper.light + wallpaper.dark + [tileSubtext]
        let unit: [Double] = colours.flatMap { [$0.r, $0.g, $0.b] }
            + [glass.dimmedOpacity, glass.subtextOpacity, glass.glassSubtextOpacity, glass.textShadowOpacity, glass.borderOpacity, tile.onFillOpacity, tile.onShadowOpacity,
               tile.stripeGlowNightOpacity, tile.stripeGlowDayOpacity, tile.stripeEdgeDayOpacity,
               wallpaper.photoDayScrimOpacity, wallpaper.photoNightScrimOpacity, wallpaper.photoJPEGQuality]
        return wallpaper.light.count == wallpaper.lightStops.count && wallpaper.dark.count == wallpaper.darkStops.count
            && wallpaper.light.count >= 2 && wallpaper.dark.count >= 2
            && (wallpaper.lightStops + wallpaper.darkStops).allSatisfy { (0...1).contains($0) }
            && unit.allSatisfy { (0...1).contains($0) }
            && wallpaper.photoMaxPixels > 0 && wallpaperPicker.columns > 0 && wallpaperPicker.previewAspect > 0
            && settings.sliderWidth > 0 && settings.valueWidth > 0
            && settings.rowSpacing >= 0 && settings.captionSpacing >= 0
            && macPanel.closeTimeout > 0 && macHUD.radius >= 0
            && litBar.tileColumns > 0 && litBar.wordsWidth > 0 && litBar.fadeSeconds >= 0 && litBar.failureSeconds > 0
            && tile.radius >= 0 && sceneCard.capsuleHeight > 0 && sceneCard.nameSize > 0 && typeColour.minContrast >= 1 && typeColour.darkenStep >= 0
    }
}

extension MacTheme {
    /// The look shipped in MacTheme.plist; nil when the plist is not in the bundle (for example
    /// `swift run`) or its `Glow` part does not parse, so every view falls back to the system look.
    public static let look: MacGlowLook? = {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: resourceExtension),
              let data = try? Data(contentsOf: url) else { return nil }
        return MacGlowLook.parse(from: data)
    }()
}
