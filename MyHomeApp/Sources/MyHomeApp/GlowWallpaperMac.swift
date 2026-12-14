// baseline-guard:allow new source file, no prior baseline
// The Mac port of the iPad "Option A" surfaces (Sources/MyHomeMobile/GlowWallpaper.swift, TypeColour.swift):
// the wallpaper gradient behind the dashboard, text on it, glass for idle cards / chips / scene tiles, and
// the type-coloured device icon. Every value comes from MacTheme.plist (`MacTheme.look`). When that is
// missing (for example `swift run`) every modifier here is a no-op or the old system look, in one switch,
// so white text never lands on a light system background.
import AppKit
import BriturnCloud
import MyHomeCore
import SwiftUI

enum MacGlow {
    static func color(_ channels: MacGlowLook.Channels) -> Color {
        Color(.sRGB, red: channels.r, green: channels.g, blue: channels.b, opacity: 1)
    }

    /// SwiftUI's system colour for a name: the Mac end of iOS `GlowTheme.systemColour(named:)`.
    static func systemColour(_ name: MacColourName) -> Color {
        switch name {
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .mint: return .mint
        case .teal: return .teal
        case .cyan: return .cyan
        case .blue: return .blue
        case .indigo: return .indigo
        case .purple: return .purple
        case .pink: return .pink
        case .brown: return .brown
        case .gray: return .gray
        }
    }

    /// A colour for an icon drawn on the near-white on tile: resolved in LIGHT appearance (a system colour is
    /// otherwise its pale dark variant), fixed as RGB, and darkened until legible (iOS `GlowTheme.onPaper`).
    static func onPaper(_ name: MacColourName, look: MacGlowLook) -> Color {
        var light = EnvironmentValues()
        light.colorScheme = .light
        let resolved = systemColour(name).resolve(in: light)
        let legible = look.legible(BriturnRGB(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue)))
        return Color(.sRGB, red: legible.red, green: legible.green, blue: legible.blue, opacity: Double(resolved.opacity))
    }

    static func shadowRadius(forBlur blur: Double) -> CGFloat { CGFloat(MacGlowLook.radius(forBlur: blur)) }
}

/// The wallpaper gradient for the system appearance: the light or the dark colours and stops.
struct MacWallpaper: View {
    @Environment(\.colorScheme) private var scheme
    let look: MacGlowLook

    var body: some View {
        let wallpaper = look.wallpaper
        let colours = scheme == .dark ? wallpaper.dark : wallpaper.light
        let stops = scheme == .dark ? wallpaper.darkStops : wallpaper.lightStops
        LinearGradient(stops: zip(colours, stops).map { Gradient.Stop(color: MacGlow.color($0), location: $1) },
                       startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}

private struct MacWallpaperSurface: ViewModifier {
    @Environment(\.colorScheme) private var systemScheme

    func body(content: Content) -> some View {
        if let look = MacTheme.look {
            // The wallpaper is drawn outside the dark override, so it follows the system appearance; the content
            // on it is dark-scheme (white text, dark glass) in both. The system scheme is published for the
            // sheets and pop-ups opened from that content (`restoringSystemScheme`).
            content
                .environment(\.macSystemScheme, systemScheme)
                .environment(\.colorScheme, .dark)
                .background { MacWallpaper(look: look) }
        } else {
            content
        }
    }
}

private struct WallpaperText: ViewModifier {
    let opacity: Double

    func body(content: Content) -> some View {
        if let glass = MacTheme.look?.glass {
            content
                .foregroundStyle(Color.white.opacity(opacity))
                .shadow(color: Color.black.opacity(glass.textShadowOpacity),
                        radius: MacGlow.shadowRadius(forBlur: glass.textShadowBlur), x: 0, y: glass.textShadowOffsetY)
        } else {
            content
        }
    }
}

/// Dark glass: a dark-scheme material, a faint white edge.
private struct GlassBackground<S: InsettableShape>: ViewModifier {
    let shape: S
    let glass: MacGlowLook.Glass

    func body(content: Content) -> some View {
        content
            .background { shape.fill(.ultraThinMaterial).environment(\.colorScheme, .dark) }
            .overlay { shape.strokeBorder(Color.white.opacity(glass.borderOpacity), lineWidth: glass.borderWidth) }
    }
}

/// A selectable chip: a selected one is the white on tile with black text, an idle one is glass.
private struct GlowChip<S: InsettableShape>: ViewModifier {
    let selected: Bool
    let shape: S

    func body(content: Content) -> some View {
        if let look = MacTheme.look {
            if selected {
                content
                    .environment(\.colorScheme, .light)
                    .foregroundStyle(Color.black)
                    .background(shape.fill(Color.white.opacity(look.tile.onFillOpacity)))
            } else {
                content.foregroundStyle(Color.white).modifier(GlassBackground(shape: shape, glass: look.glass))
            }
        } else {
            content
                .background(shape.fill(selected ? Color.primary.opacity(0.18) : Color(nsColor: .controlBackgroundColor)))
                .overlay(shape.stroke(Color.primary, lineWidth: selected ? 2 : 0))
        }
    }
}

/// The type-coloured icon of a device. A card that is off shows it white at the subtext opacity; an on
/// card shows the type colour (made legible on white); a lit light keeps the card's own contrast colour.
private struct GlowIcon: ViewModifier {
    @Environment(\.glowCardLook) private var cardLook
    let kind: DeviceKind

    func body(content: Content) -> some View {
        if let theme = MacTheme.look, let cardLook {
            switch cardLook {
            case .off: content.foregroundStyle(Color.white.opacity(theme.glass.subtextOpacity))
            case .neutral: content.foregroundStyle(MacGlow.onPaper(theme.colourName(forKind: kind.rawValue), look: theme))
            case .lit: content.foregroundStyle(.primary)
            }
        } else {
            content.foregroundStyle(cardLook == .off ? HierarchicalShapeStyle.secondary : HierarchicalShapeStyle.primary)
        }
    }
}

extension View {
    /// The dashboard's content area: wallpaper behind, dark-scheme content on it.
    func macWallpaperSurface() -> some View { modifier(MacWallpaperSurface()) }

    /// Text that sits straight on the wallpaper: white (at `opacity`) with the soft shadow of iOS `wallpaperText`.
    func wallpaperText(_ opacity: Double = 1) -> some View { modifier(WallpaperText(opacity: opacity)) }

    /// Secondary text on the wallpaper: white at the glass subtext opacity, shadowed; `.secondary` without a theme.
    @ViewBuilder
    func wallpaperSubtext(on wallpaper: Bool = true) -> some View {
        if wallpaper, let glass = MacTheme.look?.glass { wallpaperText(glass.subtextOpacity) } else { foregroundStyle(.secondary) }
    }

    /// For the root of a sheet or pop-up opened from the wallpaper surface: back to the system appearance
    /// (the surface forces dark for its own content). No-op anywhere else.
    func restoringSystemScheme() -> some View { modifier(RestoreSystemScheme()) }

    /// Dark glass behind a card-like view; the old system control background when there is no theme.
    @ViewBuilder
    func glowGlass<S: InsettableShape>(in shape: S) -> some View {
        if let glass = MacTheme.look?.glass {
            modifier(GlassBackground(shape: shape, glass: glass))
        } else {
            background(shape.fill(Color(nsColor: .controlBackgroundColor)))
        }
    }

    func glowChip<S: InsettableShape>(selected: Bool, in shape: S) -> some View {
        modifier(GlowChip(selected: selected, shape: shape))
    }

    /// The device's icon colour by the card it sits on (`DeviceKind` picks the type colour).
    func glowIcon(_ kind: DeviceKind) -> some View { modifier(GlowIcon(kind: kind)) }

    /// A state line on a card: the on tile's subtext grey, or white at the subtext opacity on glass.
    func glowSubtext() -> some View { modifier(GlowSubtext()) }
}

private struct GlowSubtext: ViewModifier {
    @Environment(\.glowCardLook) private var cardLook

    func body(content: Content) -> some View {
        if let theme = MacTheme.look, case .neutral? = cardLook {
            content.foregroundStyle(MacGlow.color(theme.tileSubtext))
        } else {
            content.foregroundStyle(.secondary)
        }
    }
}

private struct RestoreSystemScheme: ViewModifier {
    @Environment(\.macSystemScheme) private var systemScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if let systemScheme { content.environment(\.colorScheme, systemScheme) } else { content }
    }
}

private struct MacSystemSchemeKey: EnvironmentKey {
    static let defaultValue: ColorScheme? = nil
}

extension EnvironmentValues {
    /// The window's own colour scheme, published by the wallpaper surface that forces dark on its content.
    var macSystemScheme: ColorScheme? {
        get { self[MacSystemSchemeKey.self] }
        set { self[MacSystemSchemeKey.self] = newValue }
    }
}

private struct GlowCardLookKey: EnvironmentKey {
    static let defaultValue: GlowLook? = nil
}

extension EnvironmentValues {
    /// The look of the card this view sits on; nil outside a card.
    var glowCardLook: GlowLook? {
        get { self[GlowCardLookKey.self] }
        set { self[GlowCardLookKey.self] = newValue }
    }
}
