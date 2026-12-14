// baseline-guard:allow new source file, no prior baseline
// An "off" device's controls dim, so power reads at a glance. The card chrome for on/off is
// `glowCard` (GlowLook.swift).
import SwiftUI

extension View {
    /// Dims controls of a device that is known to be off. Unknown power (nil) is not dimmed,
    /// and the controls stay enabled: dragging brightness on an off light is allowed.
    func dimmedWhenOff(_ power: Bool?) -> some View {
        opacity(power == false ? 0.45 : 1)
    }
}
