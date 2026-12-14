import BriturnCloud
import SwiftUI

/// A room on the iPad Home (docs/glow-mockup/iPadHome.dc.html): the room's name and "N of M on",
/// and one slim row per device or light group. A lit light's colour glows in from the card's
/// top-right corner. The rows are real `ItemTile`s, so tapping, long-pressing and every sheet
/// behave exactly as on a tile.
struct PadRoomCard: View {
    @ObservedObject var context: HomeContext
    let room: HomeRoom
    let layout: HomeLayout

    private var m: GlowTheme.Metrics.Pad.Rooms { GlowTheme.metrics.pad.rooms }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.radius) }

    var body: some View {
        let dots = context.deviceDots(room.items, layout: layout)
        let lit = dots.on > 0
        VStack(alignment: .leading, spacing: m.contentSpacing) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: room.displayName)
                        .font(GlowTheme.font(m.nameSize, .heavy))
                        .foregroundStyle(Color.glow(.text))
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if let summary = dots.summary {
                        Text(summary)
                            .font(GlowTheme.font(m.summarySize, .bold))
                            .foregroundStyle(Color.glow(lit ? .onFill : .textDim))
                    }
                }
                if let contents = context.contentsText(room.items, layout: layout, maxTypes: m.contentsMaxTypes) {
                    Text(contents)
                        .font(GlowTheme.font(m.contentsSize, .semibold))
                        .foregroundStyle(Color.glow(.textDim))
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
        .background {
            ZStack(alignment: .topTrailing) {
                Color.glow(lit ? .cardOn : .panel)
                halo(dots.halo)
            }
            .clipShape(shape)
        }
        .overlay(shape.strokeBorder(Color.glow(lit ? .cardOnBorder : .panelBorder), lineWidth: m.borderWidth))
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

/// One device or light group inside a room card: a dot, its name and its state. A lit light is its
/// own colour, any other item that is on takes the neutral on look, an item that is off is dark.
struct PadDeviceRow: View {
    let title: String
    let state: String
    let isOn: Bool
    let busy: Bool
    /// The colour a light that is on really shows; nil takes the neutral on look.
    let light: BriturnRGB?

    private var m: GlowTheme.Metrics.Pad.Rooms { GlowTheme.metrics.pad.rooms }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.rowRadius) }

    private enum Look: Equatable {
        case lit(BriturnRGB)
        case on
        case off
    }

    private var look: Look {
        guard isOn else { return .off }
        return light.map(Look.lit) ?? .on
    }

    private var ink: Color {
        switch look {
        case .lit: return .glow(.litText)
        case .on: return .glow(.onText)
        case .off: return .glow(.controlGlyph)
        }
    }

    private var dot: Color {
        if case .off = look { return .glow(.rowDot) }
        return Color.glow(.ink).opacity(m.rowDotOpacity)
    }

    var body: some View {
        HStack(spacing: m.rowContentSpacing) {
            Circle()
                .fill(dot)
                .frame(width: m.rowDot, height: m.rowDot)
                .accessibilityHidden(true)
            Text(title)
                .font(GlowTheme.font(m.rowNameSize, .bold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if busy { ProgressView().controlSize(.mini).tint(ink) }
            Text(state)
                .font(GlowTheme.font(m.rowStateSize, .heavy))
                .opacity(m.rowStateOpacity)
                .lineLimit(1)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, m.rowHorizontalPadding)
        .frame(maxWidth: .infinity)
        .frame(height: m.rowHeight)
        .background { fill.clipShape(shape) }
        .contentShape(shape)
        .stateMotion(value: look)
    }

    @ViewBuilder private var fill: some View {
        switch look {
        case .lit(let rgb):
            ZStack {
                rgb.swiftUI
                CSSLinearGradient(angle: m.litAngle, stops: [
                    .init(color: Color.glow(.paper).opacity(m.litHighlightOpacity), location: 0),
                    .init(color: Color.glow(.paper).opacity(0), location: m.litStop)])
            }
        case .on: Color.glow(.onFill)
        case .off: Color.glow(.rowOff)
        }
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
