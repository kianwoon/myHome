// baseline-guard:allow new source file, no prior baseline
// View modifiers that make a device's on/off state readable at a glance: an
// "on" card gets a tinted fill and accent border, an "off" device's controls dim.
import SwiftUI

extension View {
    /// Card chrome: neutral fill, plus an accent tint and border while the device is on.
    /// A selected card always gets the strong accent border.
    func powerCardStyle(on: Bool, selected: Bool, cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(
                ZStack {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                    if on { shape.fill(Color.accentColor.opacity(0.08)) }
                }
            )
            .overlay(
                shape.stroke(
                    selected ? Color.accentColor
                        : (on ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.18)),
                    lineWidth: selected ? 2 : 1
                )
            )
    }

    /// Dims controls of a device that is known to be off. Unknown power (nil) is not dimmed,
    /// and the controls stay enabled: dragging brightness on an off light is allowed.
    func dimmedWhenOff(_ power: Bool?) -> some View {
        opacity(power == false ? 0.45 : 1)
    }
}
