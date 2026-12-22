import SwiftUI

/// The screen backdrop (docs/ios27-option-a): the day board's gradient in light appearance and the
/// night board's in dark, or a picture (the user's photo or one of Apple's wallpapers, from
/// `WallpaperStore`) under a dark scrim in both.
/// Gradient colours are the `GlowWallpaper*` colour sets, where each stop sits is
/// `GlowTheme.Metrics.Wallpaper`. Fills whatever it is the background of, safe areas included.
struct GlowWallpaper: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var store = WallpaperStore.shared

    /// The coordinate space of the window the wallpaper is drawn in, and (as an environment value) its
    /// frame: set by the iPad's sidebar shell, whose sections each draw the wallpaper, so one photo
    /// spans all of them without a seam.
    static let windowSpace = "glowWallpaperWindow"

    var body: some View {
        Group {
            if let photo = store.activePhoto(scheme) {
                WallpaperPhoto(image: photo)
            } else {
                WallpaperGradient(scheme: scheme)
            }
        }
        // Clipped before the safe areas are ignored, so the fill reaches every screen edge
        // without growing the view's own layout.
        .clipped()
        .ignoresSafeArea()
        // A backdrop never takes a touch. A photo is laid out over the whole window, and clipping hides
        // the rest of it but still lets it catch taps: the iPad's sidebar was dead under a photo.
        .allowsHitTesting(false)
    }
}

/// The wallpaper's gradient for one appearance. The Wallpaper sheet draws the day and the night
/// one side by side, whatever the current appearance is.
struct WallpaperGradient: View {
    let scheme: ColorScheme

    private static let tokens: [GlowTheme.Token] = [.wallpaperTop, .wallpaperMid, .wallpaperLow, .wallpaperBottom]

    var body: some View {
        let m = GlowTheme.metrics.wallpaper
        let stops = scheme == .dark ? m.darkStops : m.lightStops
        LinearGradient(stops: zip(Self.tokens, stops).map { Gradient.Stop(color: .glow($0), location: $1) },
                       startPoint: .top, endPoint: .bottom)
            .environment(\.colorScheme, scheme)
    }
}

/// The chosen photo, scaled to fill, under a dark scrim so white text stays readable. Where the
/// window's size is known (the iPad shell) the photo is laid out over the whole window and this
/// view shows its own part of it.
private struct WallpaperPhoto: View {
    let image: UIImage
    @Environment(\.wallpaperWindow) private var window
    @Environment(\.colorScheme) private var scheme

    private var scrim: Double {
        let m = GlowTheme.metrics.wallpaper
        return scheme == .dark ? m.photoNightScrimOpacity : m.photoScrimOpacity
    }

    var body: some View {
        GeometryReader { proxy in
            let own = proxy.size
            let canvas = window?.size ?? own
            let origin: CGPoint = window.map {
                let mine = proxy.frame(in: .named(GlowWallpaper.windowSpace)).origin
                return CGPoint(x: mine.x - $0.minX, y: mine.y - $0.minY)
            } ?? .zero
            ZStack {
                Image(uiImage: image).resizable().scaledToFill()
                Color.glow(.ink).opacity(scrim)
            }
            .frame(width: canvas.width, height: canvas.height)
            .clipped()
            .offset(x: -origin.x, y: -origin.y)
            .frame(width: own.width, height: own.height, alignment: .topLeading)
            .clipped()
        }
    }
}

private struct WallpaperWindowKey: EnvironmentKey {
    static let defaultValue: CGRect? = nil
}

extension EnvironmentValues {
    /// The frame (in `GlowWallpaper.windowSpace`) of the window the wallpaper spans, when several
    /// views draw it side by side.
    var wallpaperWindow: CGRect? {
        get { self[WallpaperWindowKey.self] }
        set { self[WallpaperWindowKey.self] = newValue }
    }
}

/// A button whose label is interactive glass: the glass itself answers the touch, and the label dims its
/// own words when disabled. The system's `.plain` style would fade the glass along with them.
struct GlassLabelButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// See `glowProminent`. The colours are the theme's own, not `.primary`: on glass the system draws
/// `.primary` as a fill in translucent grey (seen on the iPad's voice card, iOS 27).
private struct GlowProminent<S: Shape>: ViewModifier {
    let shape: S
    let onGlass: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let night = scheme == .dark
        let fill = Color.glow(night ? .paper : .ink)
        let words = content.foregroundStyle(Color.glow(night ? .ink : .paper))
        if onGlass {
            words.background(fill, in: shape)
        } else {
            words.glassEffect(Glass.regular.tint(fill).interactive(), in: shape)
        }
    }
}

extension ShapeStyle where Self == Color {
    /// Secondary words on glass (a tile's state, a card's contents, a row's detail). Not the system's
    /// `.secondary`: that grey is made for plain backgrounds and takes on the colour behind clear
    /// glass (2.5:1 to 4.9:1 on Apple's wallpapers, 2026-12-22; small text needs 4.5:1).
    static var glassSubtext: Color { Color.primary.opacity(GlowTheme.metrics.glass.glassSubtextOpacity) }
}

extension View {
    /// Real system glass in `shape`, exactly as the system draws it: no tint of ours, so the user's
    /// Liquid Glass slider (Settings, Appearance; iOS 27) and Reduce Transparency decide the look, live.
    /// `interactive` makes it react to touch. For a surface on the wallpaper only: what sits on glass
    /// takes a fill (`glowGlassFill`, `glowProminent(onGlass:)`), never a second layer of glass.
    func glowGlass(in shape: some Shape, interactive: Bool = false) -> some View {
        glassEffect(interactive ? Glass.regular.interactive() : Glass.regular, in: shape)
    }

    /// A quiet button or the chosen row / segment on a glass surface: the system's own fill, which
    /// darkens light glass and lightens dark glass, so it shows at both ends of the Liquid Glass slider
    /// (a white fill disappears on Tinted day glass). `active` false draws nothing.
    func glowGlassFill(in shape: some Shape, active: Bool = true) -> some View {
        background(active ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear), in: shape)
    }

    /// The one main action of a surface (talk, send, Run, Connect): ink with paper words by Day, paper
    /// with ink words by Night, so it stands out at both ends of the Liquid Glass slider. Straight on
    /// the wallpaper it is tinted system glass; on a glass card (`onGlass`) a fill of the same colour.
    func glowProminent(in shape: some Shape, onGlass: Bool) -> some View {
        modifier(GlowProminent(shape: shape, onGlass: onGlass))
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
