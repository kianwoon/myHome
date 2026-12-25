import BriturnCloud
import HomeReach
import SwiftUI
import UIKit

/// The one look every "on" item shares unless it is a light with a known colour: a
/// `.primary` fill with the system background on top. Both adapt to light and dark mode.
enum OnLook {
    static var fill: Color { .primary }
    static var foreground: Color { Color(.systemBackground) }
    /// Track of a switch that is on. Not `fill`: the switch knob is always white, so a
    /// `.primary` track hides it in dark mode. A mid grey stays clear of both the knob and
    /// the off track in light and dark mode, and carries no colour of its own.
    static var control: Color { Color(.systemGray) }
}

/// Every switch in the app: the system switch on the neutral `OnLook.control` track, so its
/// knob stays visible whatever tint the screen carries.
struct NeutralSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(OnLook.control)
    }
}

/// What colour a Briturn light really shows, as SwiftUI colours. The maths is
/// `BriturnRGB` / `BriturnState.displayColour`; this reads the two white-temperature
/// endpoints from the asset catalog and wraps the result.
enum LightTint {
    /// Asset-catalog colour sets for the warm and cool ends of the white range.
    private static let warmAsset = "LightWarmWhite"
    private static let coolAsset = "LightCoolWhite"

    /// Warm and cool white as RGB; nil if an asset is missing, so white lights then fall back to the neutral look.
    static let endpoints: (warm: BriturnRGB, cool: BriturnRGB)? = {
        guard let warm = asset(warmAsset), let cool = asset(coolAsset) else { return nil }
        return (warm, cool)
    }()

    private static func asset(_ name: String) -> BriturnRGB? {
        guard let colour = UIColor(named: name) else { return nil }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        guard colour.getRed(&red, green: &green, blue: &blue, alpha: nil) else { return nil }
        return BriturnRGB(red: Double(red), green: Double(green), blue: Double(blue))
    }

    static func color(_ rgb: BriturnRGB) -> Color {
        Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1)
    }

    /// Text and icon colour that reads best on `rgb`: white or black, whichever has the higher contrast.
    static func foreground(on rgb: BriturnRGB) -> Color {
        rgb.prefersWhiteForeground ? .white : .black
    }

    /// Same, for a colour built by `color(_:)`; the neutral on foreground if it cannot be read back.
    static func foreground(on colour: Color) -> Color {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        guard UIColor(colour).getRed(&red, green: &green, blue: &blue, alpha: nil) else { return OnLook.foreground }
        return foreground(on: BriturnRGB(red: Double(red), green: Double(green), blue: Double(blue)))
    }

    /// The colour a light shows; nil when it is off, its reading is the launch cache, or it has none.
    static func rgb(_ row: BriturnRow) -> BriturnRGB? {
        guard row.isOn == true, !row.stale, let state = row.state, let ends = endpoints else { return nil }
        return state.displayColour(warm: ends.warm, cool: ends.cool)
    }

    /// The average of the group's lights that are on and have a colour; nil when none qualify.
    static func rgb(_ group: BriturnGroup) -> BriturnRGB? {
        BriturnRGB.average(group.rows.compactMap(rgb))
    }

    static func color(_ row: BriturnRow) -> Color? { rgb(row).map(color) }

    /// The average brightness of the group's lights that are on and freshly read, as a fraction
    /// of full (0...1); nil when none qualify.
    static func brightness(_ group: BriturnGroup) -> Double? {
        let level = LitLight.averageLevel(group.rows.map { row in
            LitLight(id: row.id, isOn: row.stale ? nil : row.isOn, percent: row.state?.brightnessPercent,
                     percentIsOld: row.stateViaBLE)
        })
        return level.map { $0 / Double(BriturnControlRange.percent.upperBound) }
    }

    /// What a scene's light step will show; nil when its colour cannot be read.
    static func rgb(_ look: LightLook) -> BriturnRGB? {
        switch look {
        case .colour(let hex, _):
            return BriturnColour.parse(hex).map(BriturnRGB.init(bytes:))
        case .white(let cct, _):
            return endpoints.map { BriturnRGB.white(cct: cct, warm: $0.warm, cool: $0.cool) }
        case .brightness:
            return nil
        }
    }
}

extension HomeContext {
    /// The colour of a light item that is on; nil for everything else (devices, speakers, a light
    /// that is off, stale or reports no colour), which then takes the neutral `OnLook`.
    func lightColour(_ item: HomeItem) -> Color? {
        lightRGB(item).map(LightTint.color)
    }

    /// The same colour as channels, for mixing toward white or black.
    func lightRGB(_ item: HomeItem) -> BriturnRGB? {
        guard case .lights(let group) = item, isOn(item) == true else { return nil }
        return LightTint.rgb(group)
    }

    /// What a lit light is called: a white's temperature ("Warm white") or a colour's hue ("Ocean"),
    /// from the first lit light of the group; nil for anything else or when it cannot be named.
    func lightColourName(_ item: HomeItem) -> String? {
        guard case .lights(let group) = item, lightRGB(item) != nil,
              let state = group.rows.first(where: { LightTint.rgb($0) != nil })?.state else { return nil }
        if state.hasColour {
            return GlowTheme.hueName(red: Double(state.r), green: Double(state.g), blue: Double(state.b))
        }
        let white = state.w + state.cool
        return white > 0 ? GlowTheme.whiteName(coolShare: Double(state.cool) / Double(white)) : nil
    }

    /// How bright a lit light item is, 0...1; nil for everything else and for a light with no fresh reading.
    func lightBrightness(_ item: HomeItem) -> Double? {
        guard case .lights(let group) = item, isOn(item) == true else { return nil }
        return LightTint.brightness(group)
    }

    /// The colour of the brightest lit light, for the ambient halo; nil when no light is lit.
    var haloColour: Color? {
        allItems
            .compactMap { item in lightColour(item).map { (colour: $0, level: lightBrightness(item) ?? 0) } }
            .max { $0.level < $1.level }?.colour
    }
}
