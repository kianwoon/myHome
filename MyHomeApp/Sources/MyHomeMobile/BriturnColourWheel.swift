import BriturnCloud
import SwiftUI

/// Briturn-style colour plate, ported from the desktop wheel: hue is the angle
/// (clockwise from 3 o'clock), saturation the radius, white at the centre.
/// Brightness is a separate slider, so the wheel only picks full-value colours.
/// It only edits the bound hue and saturation; the owner decides when to send.
struct BriturnColourWheel: View {
    @Binding var hue: Double
    @Binding var saturation: Double
    /// Knob diameter and hue-gradient stops, from the app's layout config.
    let knobSize: Double
    let hueSteps: Int
    /// Called when a drag starts, so the owner stops mirroring light state.
    var onBegin: () -> Void = {}
    /// Called when the drag lifts, so the owner can send the picked colour.
    var onEnd: () -> Void = {}

    private var hueStops: [Gradient.Stop] {
        (0...hueSteps).map { step in
            let turn = Double(step) / Double(hueSteps)
            return Gradient.Stop(color: Color(hue: turn, saturation: 1, brightness: 1), location: turn)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let radius = side / 2
            ZStack {
                Circle().fill(AngularGradient(stops: hueStops, center: .center))
                Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)],
                                             center: .center, startRadius: 0, endRadius: radius))
                Circle().stroke(Color.primary.opacity(0.15), lineWidth: 1)
                Circle()
                    .fill(Color(hue: hue, saturation: saturation, brightness: 1))
                    .frame(width: knobSize, height: knobSize)
                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                    .shadow(radius: 1.5)
                    .offset(x: CGFloat(cos(hue * 2 * .pi) * saturation) * radius,
                            y: CGFloat(sin(hue * 2 * .pi) * saturation) * radius)
            }
            .frame(width: side, height: side)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    onBegin()
                    let picked = BriturnColour.hueSaturation(dx: Double(value.location.x - geo.size.width / 2),
                                                             dy: Double(value.location.y - geo.size.height / 2),
                                                             radius: Double(radius))
                    hue = picked.hue
                    saturation = picked.saturation
                }
                .onEnded { _ in onEnd() })
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("briturn.control.colour")
    }
}
