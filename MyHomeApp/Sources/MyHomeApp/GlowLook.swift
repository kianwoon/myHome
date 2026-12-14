// The colour a Briturn light shows in a row's icon badge: its real colour while on (the Mac port of the
// iPhone/iPad "Glow" rule that a lit light glows in its own colour). The warm / cool white endpoints come
// from MacTheme.plist (`MacTheme.endpoints`); without them a lit light takes the plain on look.
import SwiftUI
import MyHomeCore

enum GlowLook {
    /// The colour a light shows; nil when it is off or the white endpoints are not bundled.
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
}
