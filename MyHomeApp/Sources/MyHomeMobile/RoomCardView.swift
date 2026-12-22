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

    /// The contents line of a card: "6 plugs, 6 lights, 1 more", with at most the configured
    /// number of types; nil for a set with nothing in it.
    func contentsText(_ items: [HomeItem], layout: HomeLayout, maxTypes: Int) -> String? {
        HomeContents(items, types: layout.categoryTypes ?? [:])
            .text(maxTypes: maxTypes, singular: layout.categoryTypeSingular ?? [:])
    }
}

/// The look of a room or type card (docs/ios27-option-a/RoomsOptionA.dc.html): a glass card with a
/// row of circles, one per device type it holds (near-white with the icon in the colour of a lit
/// tile when something of that type is on, a faint circle when none is), the name, what the card
/// holds ("6 plugs, 6 lights, 1 more") and "4 on" or a dimmed "All off". A type card shows its one
/// type larger and always has a state line (`RoomStatus.stateLine`). Only a label: the caller wraps
/// it in a link.
struct RoomCardLook: View {
    let name: Text
    let status: RoomStatus
    /// What the card holds, by type; nil shows no line.
    var contents: String?
    /// A card of the Types grid: one larger icon and the full state line.
    var isTypeCard = false

    private var m: GlowTheme.Metrics.Rooms { GlowTheme.metrics.rooms }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.cardRadius) }

    var body: some View {
        VStack(alignment: .leading, spacing: m.cardSpacing) {
            glyphRow
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                name
                    .font(GlowTheme.font(m.nameSize, .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let contents {
                    Text(contents)
                        .font(GlowTheme.font(m.contentsSize, .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .padding(.top, m.contentsTopPadding)
                }
                statusLine
            }
        }
        .padding(m.cardPadding)
        // Grows to the row's height, so the cards of a row match the tallest (`EqualHeightGrid`).
        .frame(maxWidth: .infinity, minHeight: m.cardHeight, maxHeight: .infinity, alignment: .topLeading)
        // The glass is the card's own, as on a tile, so its grey words and its circles are drawn as the
        // tiles' are. On clear glass the grey reads better than over a glass background (iPadOS 27: 3.5:1
        // against 2.5:1); on tinted glass it is about the same (3:1).
        .glowGlass(in: shape, interactive: true)
        .contentShape(shape)
        .stateMotion(value: status)
    }

    /// "4 on" in bold white; "All off" dimmed; nothing for a set with no switchable item.
    @ViewBuilder private var statusLine: some View {
        if isTypeCard {
            typeStatusLine
        } else if !status.on.isEmpty {
            Text("rooms.status.on \(status.on.count)")
                .font(GlowTheme.font(m.summarySize, .bold))
                .foregroundStyle(.primary)
        } else if status.switchable {
            Text("rooms.allOff")
                .font(GlowTheme.font(m.summarySize, .regular))
                .foregroundStyle(.secondary)
        }
    }

    /// A type card's line: "3 on", "All off", "2 open, 2 closed", then ", 1 offline" in red.
    @ViewBuilder private var typeStatusLine: some View {
        let line = status.stateLine
        let lit = !status.on.isEmpty || status.open > 0
        // The pieces are joined as `Text`, so each takes only a weight; the one scaled font goes on the line.
        let words = line.text.map {
            Text($0).fontWeight(lit ? .bold : .regular).foregroundStyle(lit ? .primary : .secondary)
        }
        let offline = line.offline > 0
            ? Text("rooms.status.offline \(line.offline)")
                .fontWeight(.regular).foregroundStyle(Color.glow(.dangerText))
            : nil
        Group {
            switch (words, offline) {
            case (let words?, let offline?):
                words + Text("rooms.status.separator").fontWeight(.regular).foregroundStyle(.secondary) + offline
            case (let only?, nil): only
            case (nil, let only?): only
            case (nil, nil): EmptyView()
            }
        }
        .font(GlowTheme.font(m.summarySize))
    }

    /// The circles of the types the card holds, in one row: as many as fit the card's width. A type
    /// card shows only its own type, larger.
    private var glyphRow: some View {
        let size = isTypeCard ? m.typeIconSize : m.dotSize
        let glyphSize = isTypeCard ? m.typeGlyphSize : m.dotGlyphSize
        return SingleRowLayout(spacing: m.dotSpacing) {
            ForEach(isTypeCard ? Array(status.types.prefix(1)) : status.types) { glyph in
                // Lit: a tile's lit icon (the status colour, the glyph in contrast ink).
                Circle().fill(glyph.lit ? glyph.tint : Color.primary.opacity(m.offFillOpacity))
                    .glowSquare(size)
                    .overlay {
                        Image(systemName: glyph.symbol)
                            .font(GlowTheme.font(glyphSize, .semibold))
                            .foregroundStyle(glyph.lit ? AnyShapeStyle(LightTint.foreground(on: glyph.tint)) : AnyShapeStyle(.secondary))
                    }
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

/// Lays its children out left to right in one row and leaves out (off to the right, so a clip hides
/// them) the ones that do not fit the width it is given.
private struct SingleRowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let total = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1))
        return CGSize(width: min(total, proposal.width ?? total), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let fits = x + size.width <= bounds.maxX + 0.5
            subview.place(at: CGPoint(x: fits ? x : bounds.maxX + bounds.width, y: bounds.minY), proposal: .unspecified)
            if fits { x += size.width + spacing }
        }
    }
}
