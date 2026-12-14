import BriturnCloud
import SwiftUI

/// One dot per device or light of a set, and how many are on. It counts exactly what
/// `HomeContext.counts` counts (a Tuya device or speaker with a known state, every light of a
/// group), so the dots and "N of M on" always agree. Each dot carries the SF Symbol of its device.
struct DeviceDots: Equatable {
    struct Dot: Equatable {
        enum Look: Equatable {
            /// A lit light, in the colour it really shows.
            case light(BriturnRGB)
            /// Something else that is on: the neutral on look.
            case on
            case off
            /// No on/off reading (offline, or a device such as a curtain with no power switch):
            /// drawn dim so the card still shows everything it holds, but not counted in "N of M on".
            case unknown
        }

        let look: Look
        /// The device's own icon (`HomeLayout.icon(for:)`).
        let symbol: String
    }

    var dots: [Dot] = []

    var total: Int { dots.filter { $0.look != .unknown }.count }
    var on: Int { dots.filter { $0.look != .off && $0.look != .unknown }.count }

    /// The colour of the first lit light, for the card's glow; nil when none is lit.
    var halo: BriturnRGB? {
        for dot in dots { if case .light(let colour) = dot.look { return colour } }
        return nil
    }

    /// "All off", "2 of 5 on", or nothing for a set with no switchable device.
    var summary: String? {
        if total == 0 { return nil }
        return on == 0 ? String(localized: "rooms.allOff") : HomeText.onOf(on, total)
    }
}

extension HomeContext {
    func deviceDots(_ items: [HomeItem], layout: HomeLayout) -> DeviceDots {
        var result = DeviceDots()
        for item in items {
            let symbol = layout.icon(for: item)
            switch item {
            case .device, .speaker, .cast:
                let look: DeviceDots.Dot.Look = isOn(item).map { $0 ? .on : .off } ?? .unknown
                result.dots.append(.init(look: look, symbol: symbol))
            case .lights(let group):
                for row in group.rows {
                    if row.isOn == true {
                        let look = LightTint.rgb(row).map(DeviceDots.Dot.Look.light) ?? .on
                        result.dots.append(.init(look: look, symbol: symbol))
                    } else {
                        result.dots.append(.init(look: .off, symbol: symbol))
                    }
                }
            }
        }
        return result
    }

    /// The contents line of a card: "2 lights", "3 lights · Fans ×1", with at most the configured
    /// number of types; nil for a set with nothing in it.
    func contentsText(_ items: [HomeItem], layout: HomeLayout, maxTypes: Int) -> String? {
        HomeContents(items, types: layout.categoryTypes ?? [:])
            .text(maxTypes: maxTypes, singular: layout.categoryTypeSingular ?? [:])
    }
}

/// The look of a room or type card (docs/glow-mockup/Rooms.dc.html): a wrapped set of glyphs, one
/// per device in its own icon (a lit light in its own colour with a glow), the name, what the card
/// holds ("2 lights") and "N of M on". With something on, the card is a little lighter and the first
/// lit light's colour glows in from its top-right corner. Only a label: the caller wraps it in a link.
struct RoomCardLook: View {
    let name: Text
    let dots: DeviceDots
    /// What the card holds, by type; nil shows no line.
    var contents: String?

    private var m: GlowTheme.Metrics.Rooms { GlowTheme.metrics.rooms }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.cardRadius) }
    private var lit: Bool { dots.on > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            dotRows
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                name
                    .font(GlowTheme.font(m.nameSize, .heavy))
                    .foregroundStyle(Color.glow(.text))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let contents {
                    Text(contents)
                        .font(GlowTheme.font(m.contentsSize, .semibold))
                        .foregroundStyle(Color.glow(.textSecondary))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                if let summary = dots.summary {
                    Text(summary)
                        .font(GlowTheme.font(m.summarySize, .semibold))
                        .foregroundStyle(Color.glow(lit ? .onFill : .textMuted))
                }
            }
        }
        .padding(m.cardPadding)
        .frame(maxWidth: .infinity, minHeight: m.cardHeight, maxHeight: m.cardHeight, alignment: .topLeading)
        .background {
            ZStack(alignment: .topTrailing) {
                Color.glow(lit ? .cardOn : .surface)
                halo
            }
            .clipShape(shape)
        }
        .overlay(shape.strokeBorder(Color.glow(lit ? .cardOnBorder : .border), lineWidth: m.borderWidth))
        .contentShape(shape)
        .stateMotion(value: dots)
    }

    /// The glow: a blurred ellipse that starts above and outside the card's top-right corner.
    private var halo: some View {
        Ellipse()
            .fill(dots.halo?.swiftUI ?? .clear)
            .frame(width: m.haloWidth, height: m.haloHeight)
            .blur(radius: m.haloBlur)
            .opacity(dots.halo == nil ? 0 : m.haloOpacity)
            .offset(x: m.haloOffsetX, y: m.haloOffsetY)
            .accessibilityHidden(true)
    }

    /// The glyphs, wrapped at the configured width and held to the configured number of rows (the
    /// contents line and the counts still tell the whole story).
    private var dotRows: some View {
        let perRow = max(1, Int((m.dotsMaxWidth + m.dotSpacing) / (m.dotSize + m.dotSpacing)))
        let shown = Array(dots.dots.prefix(perRow * max(1, m.maxDotRows)))
        let rows = stride(from: 0, to: shown.count, by: perRow).map { Array(shown[$0..<min($0 + perRow, shown.count)]) }
        return VStack(alignment: .leading, spacing: m.dotSpacing) {
            ForEach(rows.indices, id: \.self) { row in
                HStack(spacing: m.dotSpacing) {
                    ForEach(rows[row].indices, id: \.self) { dot in
                        dotView(rows[row][dot])
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// A circle holding the device's own glyph: a lit light fills with its colour and glows, other
    /// things that are on take the neutral on look, anything off is dark.
    private func dotView(_ dot: DeviceDots.Dot) -> some View {
        let fill: Color, ink: Color
        switch dot.look {
        case .light(let colour): (fill, ink) = (colour.swiftUI, .glow(.litText))
        case .on: (fill, ink) = (.glow(.onFill), .glow(.onText))
        case .off: (fill, ink) = (.glow(.segmentOff), .glow(.controlGlyph))
        case .unknown: (fill, ink) = (.glow(.segmentOff), .glow(.textDim))
        }
        return Circle().fill(fill)
            .frame(width: m.dotSize, height: m.dotSize)
            .overlay {
                Image(systemName: dot.symbol)
                    .font(.system(size: m.dotGlyphSize, weight: .semibold))
                    .foregroundStyle(ink)
            }
            .shadow(color: lightColour(dot.look) ?? .clear, radius: GlowTheme.radius(forBlur: m.dotGlowBlur))
    }

    private func lightColour(_ look: DeviceDots.Dot.Look) -> Color? {
        if case .light(let colour) = look { return colour.swiftUI }
        return nil
    }
}
