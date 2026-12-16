import SwiftUI

/// One owner for a tile's touch: a short tap runs the button's action, a touch held for
/// `holdSeconds` runs `onHold` instead (the tile's control card). The two are exclusive (the hold
/// goes first, and a tap only counts once the hold has failed), so lifting after a hold never
/// reaches the action. The button is never `.disabled`: a busy or offline tile still opens its card,
/// and the action itself decides whether a tap may switch.
struct TileButtonStyle: PrimitiveButtonStyle {
    let holdSeconds: Double
    let onHold: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .gesture(LongPressGesture(minimumDuration: holdSeconds)
                .onEnded { _ in onHold() }
                .exclusively(before: TapGesture().onEnded { configuration.trigger() }))
    }
}

/// The light stripe of an item that is on: a slim capsule along the glass card's leading edge in the
/// item's status colour, glowing at Night; by Day a thin dark edge keeps a pale colour visible on the
/// light glass. Sizes and opacities: GlowTheme.plist `tile.stripe…`. Add it to the card's content
/// BEFORE the glass, as the words are: a background is painted over by the glass, and an overlay
/// after the glass is blurred into it.
struct LightStripe: View {
    let colour: Color
    @Environment(\.colorScheme) private var scheme

    private var m: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }

    var body: some View {
        let night = scheme == .dark
        Capsule()
            .fill(colour)
            .overlay {
                if !night {
                    Capsule().strokeBorder(Color.glow(.ink).opacity(m.stripeEdgeDayOpacity), lineWidth: m.stripeEdgeWidth)
                }
            }
            .frame(width: m.stripeWidth)
            .shadow(color: colour.opacity(night ? m.stripeGlowNightOpacity : m.stripeGlowDayOpacity),
                    radius: GlowTheme.radius(forBlur: m.stripeGlowBlur))
            .padding(.vertical, m.stripeVerticalInset)
            .padding(.leading, m.stripeInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// The light stripe over the card when `colour` is set (the item is on); nothing when it is nil.
    func lightStripe(_ colour: Color?) -> some View {
        overlay { if let colour { LightStripe(colour: colour) } }
    }

    /// A lit icon: the glyph in the contrast ink (white or black) on a solid circle of the status
    /// colour, readable on dark and light glass alike. With no colour (off) the glyph keeps `.primary`
    /// and has no well.
    func litIcon(_ colour: Color?) -> some View {
        foregroundStyle(colour.map { LightTint.foreground(on: $0) } ?? Color.primary)
            .background { if let colour { Circle().fill(colour) } }
    }

    /// "Turn off <item>?" for a Keep-on item, shared by the tile's tap and the card's power button.
    /// Confirming is the only way past Keep on (`overridingKeepOn`).
    func keepOnOffDialog(context: HomeContext, item: HomeItem, isPresented: Binding<Bool>) -> some View {
        confirmationDialog("keepOn.confirm.title \(item.title)", isPresented: isPresented, titleVisibility: .visible) {
            Button("keepOn.confirm.action", role: .destructive) {
                Task { await context.userSwitch(item, false, overridingKeepOn: true) }
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("keepOn.confirm.message")
        }
    }

    /// A light impact when a switch of the item with `key` worked, an error haptic when it did not.
    /// Driven by the switch's result (`HomeContext.lastSwitch`), not by the tap. `muted` is for the
    /// tile behind its own card, so one switch gives one haptic.
    func switchHaptics(context: HomeContext, key: String, muted: Bool = false) -> some View {
        sensoryFeedback(trigger: context.lastSwitch) { _, event in
            guard let event, event.key == key, !muted else { return nil }
            return event.succeeded ? .impact(weight: .light) : .error
        }
    }
}
