import BriturnCloud
import SwiftUI

/// A room on the iPad Home (docs/ios27-option-a): a glass card with the room's name and "N of M on",
/// and one slim row per device or light group. A lit light's colour glows in from the card's
/// top-right corner. The rows are real `ItemTile`s, so tapping, long-pressing and every sheet
/// behave exactly as on a tile.
struct PadRoomCard: View {
    @ObservedObject var context: HomeContext
    let room: HomeRoom
    let layout: HomeLayout

    private var m: GlowTheme.Metrics.Pad.Rooms { GlowTheme.metrics.pad.rooms }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.radius) }
    private var paper: Color { Color.glow(.paper) }

    var body: some View {
        let dots = context.deviceDots(room.items, layout: layout)
        let lit = dots.on > 0
        let subtext = GlowTheme.metrics.glass.subtextOpacity
        VStack(alignment: .leading, spacing: m.contentSpacing) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: room.displayName)
                        .font(GlowTheme.font(m.nameSize, .heavy))
                        .foregroundStyle(paper)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if let summary = dots.summary {
                        Text(summary)
                            .font(GlowTheme.font(m.summarySize, .bold))
                            .foregroundStyle(lit ? paper : paper.opacity(GlowTheme.metrics.rooms.idleOpacity))
                    }
                }
                if let contents = context.contentsText(room.items, layout: layout, maxTypes: m.contentsMaxTypes) {
                    Text(contents)
                        .font(GlowTheme.font(m.contentsSize, .semibold))
                        .foregroundStyle(paper.opacity(subtext))
                        .lineLimit(1)
                }
            }
            VStack(spacing: m.rowSpacing) {
                ForEach(room.items) { item in
                    ItemTile(context: context, item: item, layout: layout, face: .row)
                }
            }
        }
        .padding(m.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Glass as a background (no `GlassEffectContainer`), so the rows keep their own colours.
        .background {
            ZStack(alignment: .topTrailing) {
                shape.fill(.clear).glowGlass(in: shape)
                halo(dots.halo).clipShape(shape)
            }
        }
        .stateMotion(value: dots)
    }

    /// The glow: a blurred ellipse in the colour of the first lit light, above and outside the corner.
    private func halo(_ colour: BriturnRGB?) -> some View {
        Ellipse()
            .fill(colour?.swiftUI ?? .clear)
            .frame(width: m.haloWidth, height: m.haloHeight)
            .blur(radius: m.haloBlur)
            .opacity(colour == nil ? 0 : m.haloOpacity)
            .offset(x: m.haloOffsetX, y: m.haloOffsetY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// One device or light group inside a room card, with the same rules as `TileView`: ON is a
/// near-white row with black text and the icon in `tint`; OFF is plain on the glass; an item that
/// cannot be reached is dimmed with a red state.
struct PadDeviceRow: View {
    let icon: String
    let title: String
    let state: String
    let isOn: Bool
    let busy: Bool
    /// The icon colour of an item that is on (`HomeContext.iconColour`).
    let tint: Color
    var offline = false

    private var m: GlowTheme.Metrics.Pad.Rooms { GlowTheme.metrics.pad.rooms }
    private var glass: GlowTheme.Metrics.Glass { GlowTheme.metrics.glass }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.rowRadius) }

    private var lit: Bool { isOn && !offline }
    private var nameInk: Color { lit ? .glow(.ink) : .glow(.paper) }
    private var stateInk: Color {
        if offline { return .glow(.dangerText) }
        return lit ? .glow(.tileSubtext) : Color.glow(.paper).opacity(glass.subtextOpacity)
    }

    var body: some View {
        HStack(spacing: m.rowContentSpacing) {
            Image(systemName: icon)
                .font(.system(size: m.rowGlyph))
                .foregroundStyle(lit ? tint : Color.glow(.paper))
                .frame(width: m.rowGlyph)
                .accessibilityHidden(true)
            Text(title)
                .font(GlowTheme.font(m.rowNameSize, .bold))
                .foregroundStyle(nameInk)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if busy { ProgressView().controlSize(.mini).tint(nameInk) }
            Text(state)
                .font(GlowTheme.font(m.rowStateSize, .heavy))
                .foregroundStyle(stateInk)
                .lineLimit(1)
        }
        .padding(.horizontal, m.rowHorizontalPadding)
        .frame(maxWidth: .infinity)
        .frame(height: m.rowHeight)
        .background { if lit { litFill } }
        .contentShape(shape)
        .opacity(offline ? glass.dimmedOpacity : 1)
        .stateMotion(value: lit)
    }

    private var litFill: some View {
        shape.fill(Color.glow(.paper).opacity(GlowTheme.metrics.tile.onFillOpacity))
    }
}

/// A linear gradient along a CSS angle (0 up, 90 right, clockwise, in degrees) across a box of any
/// shape: the gradient line is as long as CSS makes it, so the ends touch the box's corners.
struct CSSLinearGradient: View {
    let angle: Double
    let stops: [Gradient.Stop]

    private static let degreesPerHalfTurn = 180.0
    private static let half = 0.5

    var body: some View {
        GeometryReader { box in
            let width = max(box.size.width, 1), height = max(box.size.height, 1)
            let turn = angle * .pi / Self.degreesPerHalfTurn
            let length = abs(width * sin(turn)) + abs(height * cos(turn))
            let dx = sin(turn) * length * Self.half / width
            let dy = -cos(turn) * length * Self.half / height
            Rectangle().fill(LinearGradient(
                stops: stops,
                startPoint: UnitPoint(x: Self.half - dx, y: Self.half - dy),
                endPoint: UnitPoint(x: Self.half + dx, y: Self.half + dy)))
        }
    }
}
