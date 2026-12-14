// baseline-guard:allow new source file, no prior baseline
// The Mac port of the iPhone/iPad "Glow" colour rules (Sources/MyHomeMobile/LightTint.swift, OnLook):
// bright means on, dark means off. With MacTheme.plist bundled (the iPad "Option A" look) an on item is the
// near-white tile, an off one dark glass, and a Briturn light that is on glows in its real colour; the icon
// of an on device carries its type colour (GlowWallpaperMac.swift). Without the plist an on item is a
// `.primary` fill with the window background on top (adapts to light and dark mode, no palette) and off
// keeps the neutral card.
import AppKit
import SwiftUI
import MyHomeCore

/// What a card looks like for its device's power.
enum GlowLook: Equatable {
    /// Off or unknown: the neutral control-background card.
    case off
    /// On, no known colour: `.primary` fill, content in the window background (iOS `OnLook`).
    case neutral
    /// A Briturn light that is on, in the colour it really shows.
    case lit(BriturnRGB)

    /// Track of a switch or slider that is on: a mid grey clear of both the knob and the off track
    /// in light and dark mode (iOS `OnLook.control`).
    static var control: Color { Color(nsColor: .systemGray) }

    /// The look of an item that is `on`; a known light colour wins over the neutral on look.
    static func of(on: Bool, rgb: BriturnRGB? = nil) -> GlowLook {
        guard on else { return .off }
        return rgb.map(GlowLook.lit) ?? .neutral
    }

    /// The colour a light shows; nil when it is off or the white endpoints are not bundled
    /// (then it takes the neutral on look, as on iOS).
    static func rgb(_ state: DeviceStore.BriturnState?) -> BriturnRGB? {
        guard let state = state, state.on, let ends = MacTheme.endpoints else { return nil }
        return state.displayColour(warm: ends.warm, cool: ends.cool)
    }

    /// The average colour of the group members that are on and have one; nil when none qualify.
    @MainActor static func rgb(members: [Device], in store: DeviceStore) -> BriturnRGB? {
        BriturnRGB.average(members.compactMap { rgb(store.briturnStatus[$0.id]) })
    }

    static func color(_ rgb: BriturnRGB) -> Color {
        Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1)
    }

    /// Gap between a selected card and its ring, so the ring shows against a `.primary` fill too.
    fileprivate static let selectionGap: CGFloat = 4
}

/// Card chrome for a `GlowLook`, in the iPad "Option A" look when MacTheme.plist is bundled: an idle card is
/// dark glass with white text; an on card is the near-white tile with black text and its subtext grey (content
/// in the light scheme, so sliders and pop-ups are native light controls); a lit light is its real colour.
/// Without the plist it is the old system look: the content gets the scheme opposite the fill's brightness
/// (as iOS GroupLightRow does) and the fill is drawn outside that environment so `.primary` keeps its meaning.
struct GlowCardStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let look: GlowLook
    let selected: Bool
    let cornerRadius: CGFloat

    private var contentScheme: ColorScheme {
        switch look {
        case .off: return MacTheme.look == nil ? scheme : .dark
        case .neutral: return MacTheme.look == nil ? (scheme == .dark ? .light : .dark) : .light
        case .lit(let rgb): return rgb.prefersWhiteForeground ? .dark : .light
        }
    }

    private var fill: Color {
        switch look {
        case .off: return Color(nsColor: .controlBackgroundColor)
        case .neutral: return MacTheme.look.map { Color.white.opacity($0.tile.onFillOpacity) } ?? .primary
        case .lit(let rgb): return GlowLook.color(rgb)
        }
    }

    /// Text colours of the card's content: primary and secondary levels (nil = the system's own).
    private var textStyles: (primary: Color, secondary: Color)? {
        guard let theme = MacTheme.look else { return nil }
        switch look {
        case .off: return (.white, Color.white.opacity(theme.glass.subtextOpacity))
        case .neutral: return (.black, MacGlow.color(theme.tileSubtext))
        case .lit(let rgb):
            let ink: Color = rgb.prefersWhiteForeground ? .white : .black
            return (ink, ink.opacity(theme.glass.subtextOpacity))
        }
    }

    func body(content: Content) -> some View {
        let radius = MacTheme.look.map { CGFloat($0.tile.radius) } ?? cornerRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let ring = RoundedRectangle(cornerRadius: radius + GlowLook.selectionGap, style: .continuous)
        let ringColour: Color = MacTheme.look == nil ? .primary : .white
        styled(content)
            .environment(\.colorScheme, contentScheme)
            .environment(\.glowCardLook, look)
            .background { background(shape) }
            .overlay(ring.stroke(ringColour, lineWidth: 2).padding(-GlowLook.selectionGap).opacity(selected ? 1 : 0))
    }

    @ViewBuilder
    private func styled(_ content: Content) -> some View {
        if let styles = textStyles { content.foregroundStyle(styles.primary, styles.secondary) } else { content }
    }

    @ViewBuilder
    private func background(_ shape: RoundedRectangle) -> some View {
        if let theme = MacTheme.look {
            if case .off = look {
                Color.clear.glowGlass(in: shape)
            } else {
                shape.fill(fill).shadow(color: Color.black.opacity(theme.tile.onShadowOpacity),
                                        radius: MacGlow.shadowRadius(forBlur: theme.tile.onShadowBlur), x: 0, y: theme.tile.onShadowOffsetY)
            }
        } else {
            shape.fill(fill).overlay(shape.stroke(Color.secondary.opacity(look == .off ? 0.18 : 0), lineWidth: 1))
        }
    }
}

extension View {
    /// Card chrome by power state; replaces the accent-based `powerCardStyle`.
    func glowCard(_ look: GlowLook, selected: Bool, cornerRadius: CGFloat) -> some View {
        modifier(GlowCardStyle(look: look, selected: selected, cornerRadius: cornerRadius))
    }
}
