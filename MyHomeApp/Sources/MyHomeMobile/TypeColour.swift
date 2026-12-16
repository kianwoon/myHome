import BriturnCloud
import SwiftUI

extension GlowTheme {
    /// SwiftUI's system colour for a colour name (the `typeColours` config values, the tab accent):
    /// the one platform name table. Nil for a name it does not know.
    static func systemColour(named name: String) -> Color? {
        switch name {
        case "red": return .red
        case "orange": return .orange
        case "yellow": return .yellow
        case "green": return .green
        case "mint": return .mint
        case "teal": return .teal
        case "cyan": return .cyan
        case "blue": return .blue
        case "indigo": return .indigo
        case "purple": return .purple
        case "pink": return .pink
        case "brown": return .brown
        case "gray": return .gray
        default: return nil
        }
    }

    /// The colour of a configured type, or the theme's fallback when the type has none (or an unknown name).
    static func typeColour(_ name: String?, in colours: [String: String]?) -> Color {
        let theme = metrics.typeColour
        if let name, let configured = colours?[name], let colour = systemColour(named: configured) { return colour }
        return systemColour(named: theme.fallbackName) ?? .gray
    }

    /// The colour of a speaker that is on: its configured system colour, else the theme's fallback.
    static func speakerColour(_ name: String?) -> Color {
        if let name, let colour = systemColour(named: name) { return colour }
        return systemColour(named: metrics.typeColour.fallbackName) ?? .gray
    }

    /// A colour for an icon, switch track or dot drawn on the near-white fill (an on tile, a room card's
    /// on-circle, an account's circle). That fill is near-white in both appearances, so the colour is
    /// resolved in LIGHT appearance (a system colour is otherwise its pale dark variant), fixed as plain
    /// RGB, and made legible against the fill. Use it at every such site.
    static func onPaper(_ colour: Color) -> Color {
        var light = EnvironmentValues()
        light.colorScheme = .light
        let resolved = colour.resolve(in: light)
        let rgb = BriturnRGB(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
        let theme = metrics.typeColour
        let legible = legible(rgb, minContrast: theme.minContrast, step: theme.darkenStep)
        return Color(.sRGB, red: legible.red, green: legible.green, blue: legible.blue, opacity: Double(resolved.opacity))
    }

    /// `colour` as it should be drawn on the white tile: itself when its contrast against the tile is
    /// at least `minContrast`, else darkened toward black (hue kept) in `step` fractions until it is.
    static func legible(_ colour: BriturnRGB, minContrast: Double, step: Double) -> BriturnRGB {
        guard step > 0 else { return colour }
        let black = BriturnRGB(red: 0, green: 0, blue: 0)
        var darkened = colour
        var fraction = 0.0
        // `whiteContrast` is the ratio against pure white, the tile's paper fill.
        while darkened.whiteContrast < minContrast && fraction < 1 {
            fraction = min(1, fraction + step)
            darkened = colour.mixed(with: black, fraction: fraction)
        }
        return darkened
    }
}

extension HomeContext {
    /// The status colour of an item that is on, drawn on glass (its light stripe and the solid well
    /// behind its icon): the raw colour in both phases. Liquid Glass adapts to the wallpaper behind
    /// it, so one Day window holds dark and light glass, and a colour darkened for light glass turned
    /// muddy on the dark (2026-12-16, real Mac build).
    func statusColour(_ item: HomeItem, layout: HomeLayout) -> Color {
        if let rgb = lightRGB(item) { return LightTint.color(rgb) }
        return typeColour(item, layout: layout)
    }

    /// The icon colour of an item that is on (docs/ios27-option-a): a lit light's real colour, made
    /// legible on light ground; anything else the system colour its type is configured with.
    func iconColour(_ item: HomeItem, layout: HomeLayout) -> Color {
        let theme = GlowTheme.metrics.typeColour
        if let rgb = lightRGB(item) {
            return GlowTheme.legible(rgb, minContrast: theme.minContrast, step: theme.darkenStep).swiftUI
        }
        return GlowTheme.onPaper(typeColour(item, layout: layout))
    }

    /// The configured colour of the item's type. A speaker has no type name: its own
    /// `speakerColour`, else the fallback; light groups and uncategorised devices take the fallback.
    private func typeColour(_ item: HomeItem, layout: HomeLayout) -> Color {
        switch item {
        case .speaker, .cast:
            return GlowTheme.speakerColour(layout.speakerColour)
        default: break
        }
        var type: String?
        if case .named(let name) = HomeTypeGroup.kind(of: item, types: layout.categoryTypes ?? [:]) { type = name }
        return GlowTheme.typeColour(type, in: layout.typeColours)
    }
}
