import SwiftUI

/// The Home screen's backdrop: the wallpaper and, at its top-left, a blurred ellipse in the colour
/// of the brightest lit light. With no light lit (`colour` nil) there is no ellipse; the iPhone
/// passes none (its boards show the bare wallpaper).
/// Fills whatever it is the background of, safe areas included.
struct AmbientHalo: View {
    let colour: Color?
    /// The iPad's halo: a wider, fainter one at the top-left of the content column (not the window),
    /// kept inside it so it never shows behind the sidebar.
    var pad = false

    private var m: GlowTheme.Metrics.Halo { pad ? GlowTheme.metrics.pad.halo : GlowTheme.metrics.halo }

    var body: some View {
        ZStack(alignment: .topLeading) {
            GlowWallpaper()
            Ellipse()
                .fill(colour ?? .clear)
                .frame(width: m.width, height: m.height)
                // CSS `filter: blur()` takes the Gaussian radius itself, unlike a shadow's blur.
                .blur(radius: m.blur)
                .opacity(colour == nil ? 0 : m.opacity)
                .offset(x: m.offsetX, y: m.offsetY)
                .stateMotion(value: colour)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .clipped()
        .ignoresSafeArea()
    }
}
