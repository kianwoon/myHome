// The tile's row of action buttons, as the design board draws it (`.seg`): one bar across the
// tile's width, split into equal cells, so each action is a wide target. Only tiles ask for it
// (`homeSegmentLook`); rows keep the native control group. Sizes and colours: MacTheme.plist
// `Glow.macSegment`.
import MyHomeCore
import SwiftUI

/// The colours a tile's button bar is drawn in, picked by the tile from its state and the phase.
struct HomeSegmentLook: Equatable {
    var fill: Color
    var text: Color

    /// An off (glass) tile: a paper bar; ink words by Day, paper words at Night (or with no phase).
    static func glass(_ look: MacGlowLook, phase: DayPhase?) -> HomeSegmentLook {
        let segment = look.macSegment
        let day = phase == .day
        return HomeSegmentLook(fill: look.paper.color.opacity(day ? segment.offFillDayOpacity : segment.offFillNightOpacity),
                               text: day ? look.ink.color : look.paper.color)
    }

    /// A lit (white card) tile: the configured bar under ink words.
    static func lit(_ look: MacGlowLook) -> HomeSegmentLook {
        HomeSegmentLook(fill: look.macSegment.onFill.color, text: look.ink.color)
    }
}

private struct HomeSegmentLookKey: EnvironmentKey {
    static let defaultValue: HomeSegmentLook? = nil
}

extension EnvironmentValues {
    /// Set by a tile: its button rows draw the board's bar in these colours. Nil elsewhere (native).
    var homeSegmentLook: HomeSegmentLook? {
        get { self[HomeSegmentLookKey.self] }
        set { self[HomeSegmentLookKey.self] = newValue }
    }
}

/// One full-width bar of equal cells, one per action.
struct HomeTileSegments<Item: Hashable>: View {
    let items: [Item]
    let colours: HomeSegmentLook
    let title: (Item) -> String
    let accessibilityLabel: (Item) -> String
    let action: (Item) -> Void

    var body: some View {
        if let segment = MacTheme.look?.macSegment {
            HStack(spacing: CGFloat(segment.gap)) {
                ForEach(items, id: \.self) { item in
                    Button { action(item) } label: {
                        Text(title(item))
                            .font(.system(size: segment.fontSize, weight: .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: CGFloat(segment.height), maxHeight: CGFloat(segment.height))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HomeSegmentCellStyle(colours: colours, segment: segment))
                    .accessibilityLabel(accessibilityLabel(item))
                }
            }
            .padding(CGFloat(segment.padding))
            .background(RoundedRectangle(cornerRadius: segment.outerRadius, style: .continuous).fill(colours.fill))
            .frame(maxWidth: .infinity)
        }
    }
}

/// A cell: the words in the bar's text colour; pressed, the cell darkens (lightens at Night) under them.
private struct HomeSegmentCellStyle: ButtonStyle {
    let colours: HomeSegmentLook
    let segment: MacGlowLook.MacSegment
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(colours.text)
            .background(RoundedRectangle(cornerRadius: segment.innerRadius, style: .continuous)
                .fill(colours.text.opacity(configuration.isPressed ? segment.pressedOpacity : 0)))
            .opacity(enabled ? 1 : 0.5)
    }
}
