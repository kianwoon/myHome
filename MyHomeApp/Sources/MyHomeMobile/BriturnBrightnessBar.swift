import BriturnCloud
import SwiftUI
import UIKit

/// Apple Home style brightness bar: a rounded rectangle filled from the bottom
/// to the level. Drag anywhere on it; the drag is relative to where it began,
/// so a tap does not jump the level. It only edits the bound level: `onBegin`
/// and `onEnd` tell the owner when to stop mirroring state and when to send.
struct BriturnBrightnessBar: View {
    /// Brightness percent, as a Double so the fill follows the finger smoothly.
    @Binding var level: Double
    let width: Double
    let height: Double
    let cornerRadius: Double
    /// Percent between haptic ticks while dragging.
    let hapticStep: Int
    var onBegin: () -> Void = {}
    var onEnd: () -> Void = {}
    /// A touch that lifted without changing the level (a tap): nothing to send.
    var onCancel: () -> Void = {}

    @State private var dragStartLevel: Double?
    @State private var lastTick = 0
    private let haptics = UIImpactFeedbackGenerator(style: .light)

    private static let span = Double(BriturnControlRange.percent.lowerBound)...Double(BriturnControlRange.percent.upperBound)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Rectangle().fill(.quaternary)
                Rectangle().fill(.yellow)
                    .frame(height: geo.size.height * fraction)
                Text("\(Int(level.rounded()))%")
                    .font(.title2.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 12)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in drag(value.translation.height, barHeight: geo.size.height) }
                .onEnded { _ in
                    let moved = dragStartLevel.map { Int($0.rounded()) != Int(level.rounded()) } ?? false
                    dragStartLevel = nil
                    if moved { onEnd() } else { onCancel() }
                })
        }
        .frame(width: width)
        .frame(maxHeight: height)
        .accessibilityElement()
        .accessibilityLabel("briturn.control.brightness")
        .accessibilityValue("\(Int(level.rounded()))%")
        .accessibilityAdjustableAction { direction in
            onBegin()
            let step = Double(hapticStep)
            level = min(max(level + (direction == .increment ? step : -step), Self.span.lowerBound), Self.span.upperBound)
            onEnd()
        }
    }

    private var fraction: Double {
        (level - Self.span.lowerBound) / (Self.span.upperBound - Self.span.lowerBound)
    }

    private func drag(_ dy: CGFloat, barHeight: CGFloat) {
        guard barHeight > 0 else { return }
        if dragStartLevel == nil {
            dragStartLevel = level
            lastTick = tick(level)
            haptics.prepare()
            onBegin()
        }
        let range = Self.span.upperBound - Self.span.lowerBound
        let moved = Double(-dy / barHeight) * range
        level = min(max((dragStartLevel ?? level) + moved, Self.span.lowerBound), Self.span.upperBound)
        if tick(level) != lastTick {
            lastTick = tick(level)
            haptics.impactOccurred()
        }
    }

    private func tick(_ value: Double) -> Int { Int(value.rounded()) / max(hapticStep, 1) }
}
