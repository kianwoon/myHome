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

extension View {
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
