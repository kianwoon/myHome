// baseline-guard:allow new source file, no prior baseline
// The Mac port of the iPhone/iPad "Glow" colour rules (Sources/MyHomeMobile/LightTint.swift, OnLook):
// bright means on, dark means off. An on item is a `.primary` fill with the window background on top
// (adapts to light and dark mode, no palette); a Briturn light that is on glows in its real colour;
// everything off keeps the neutral card. Colour never stands for a device type.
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

/// Card chrome for a `GlowLook`. The content gets the colour scheme opposite the fill's brightness
/// (as iOS GroupLightRow does), so native text, icons and controls stay legible on a bright card;
/// the fill is drawn outside that environment so `.primary` keeps its real meaning.
struct GlowCardStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let look: GlowLook
    let selected: Bool
    let cornerRadius: CGFloat

    private var contentScheme: ColorScheme {
        switch look {
        case .off: return scheme
        case .neutral: return scheme == .dark ? .light : .dark
        case .lit(let rgb): return rgb.prefersWhiteForeground ? .dark : .light
        }
    }

    private var fill: Color {
        switch look {
        case .off: return Color(nsColor: .controlBackgroundColor)
        case .neutral: return .primary
        case .lit(let rgb): return GlowLook.color(rgb)
        }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let ring = RoundedRectangle(cornerRadius: cornerRadius + GlowLook.selectionGap, style: .continuous)
        content
            .environment(\.colorScheme, contentScheme)
            .background(shape.fill(fill))
            .overlay(shape.stroke(Color.secondary.opacity(look == .off ? 0.18 : 0), lineWidth: 1))
            .overlay(ring.stroke(Color.primary, lineWidth: 2).padding(-GlowLook.selectionGap).opacity(selected ? 1 : 0))
    }
}

extension View {
    /// Card chrome by power state; replaces the accent-based `powerCardStyle`.
    func glowCard(_ look: GlowLook, selected: Bool, cornerRadius: CGFloat) -> some View {
        modifier(GlowCardStyle(look: look, selected: selected, cornerRadius: cornerRadius))
    }
}
