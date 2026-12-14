import SwiftUI

/// The screen backdrop (docs/ios27-option-a): a vertical gradient wallpaper, the day board in light
/// appearance and the night board in dark. Colours are the `GlowWallpaper*` colour sets, where
/// each stop sits is `GlowTheme.Metrics.Wallpaper`. Fills whatever it is the background of, safe
/// areas included.
struct GlowWallpaper: View {
    @Environment(\.colorScheme) private var scheme

    private static let tokens: [GlowTheme.Token] = [.wallpaperTop, .wallpaperMid, .wallpaperLow, .wallpaperBottom]

    var body: some View {
        let m = GlowTheme.metrics.wallpaper
        let stops = scheme == .dark ? m.darkStops : m.lightStops
        LinearGradient(stops: zip(Self.tokens, stops).map { Gradient.Stop(color: .glow($0), location: $1) },
                       startPoint: .top, endPoint: .bottom)
            // Clipped before the safe areas are ignored, so the fill reaches every screen edge
            // without growing the view's own layout.
            .clipped()
            .ignoresSafeArea()
    }
}

extension View {
    /// Real iOS 26 glass in `shape`, tinted dark (`Token.glassTint` at the theme's strength) so white
    /// text stays readable over the light day wallpaper. `interactive` makes it react to touch.
    func glowGlass(in shape: some Shape, interactive: Bool = false) -> some View {
        let tint = Color.glow(.glassTint).opacity(GlowTheme.metrics.glass.tintOpacity)
        return glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
    }

    /// Text that sits straight on the wallpaper: white, with a soft shadow so it reads on the
    /// lighter parts of the day gradient.
    func wallpaperText(_ opacity: Double = 1) -> some View {
        let g = GlowTheme.metrics.glass
        return foregroundStyle(Color.glow(.paper).opacity(opacity))
            .shadow(color: Color.glow(.ink).opacity(g.textShadowOpacity),
                    radius: GlowTheme.radius(forBlur: g.textShadowBlur), x: 0, y: g.textShadowOffsetY)
    }
}
