import BriturnCloud
import SwiftUI

/// Strings with counts, shared by cards, tiles and the summary line.
enum HomeText {
    static func onOf(_ on: Int, _ total: Int) -> String {
        String(localized: "rooms.summary \(on) \(total)")
    }

    static func devicesOn(_ count: Int) -> String {
        count == 0 ? String(localized: "home.summary.none") : String(localized: "home.summary.on \(count)")
    }

    /// The Home summary line: "5 devices on in 3 rooms", or "Everything is off".
    static func summary(devices: Int, rooms: Int) -> String {
        guard devices > 0 else { return String(localized: "home.summary.allOff") }
        let inRooms = String(localized: "home.summary.rooms \(rooms)")
        return String(localized: "home.summary.joined \(devicesOn(devices)) \(inRooms)")
    }
}

/// Columns for a grid: `count` flexible columns separated by the layout spacing. In regular
/// width (iPad) with a configured `minWidth`, as many columns as fit that width instead.
func gridColumns(_ count: Int, _ layout: HomeLayout, minWidth: Double?, regular: Bool) -> [GridItem] {
    if regular, let minWidth {
        return [GridItem(.adaptive(minimum: minWidth), spacing: layout.gridSpacing)]
    }
    return Array(repeating: GridItem(.flexible(), spacing: layout.gridSpacing), count: count)
}

extension HomeLayout {
    /// Columns of a device-tile grid at the given horizontal size class.
    func tileColumns(_ sizeClass: UserInterfaceSizeClass?) -> [GridItem] {
        gridColumns(tileGridColumns, self, minWidth: tileMinWidth, regular: sizeClass == .regular)
    }

    /// Columns of the room-card grid at the given horizontal size class.
    func roomColumns(_ sizeClass: UserInterfaceSizeClass?) -> [GridItem] {
        gridColumns(roomGridColumns, self, minWidth: roomCardMinWidth, regular: sizeClass == .regular)
    }
}

/// The look of one device / light-group tile (docs/ios27-option-a): icon on the left, the name
/// (up to two lines, never cut to one) and a state line. It is only a label; the caller wraps it
/// in a Button or NavigationLink.
///
/// Every tile is glass. ON adds a light stripe along the leading edge and the icon on a solid circle
/// of `tint` (the item's status colour: a lit light's own, else its type's); OFF is plain glass; an
/// item that cannot be reached is dimmed glass with a red state. Draw tiles inside a
/// `GlassEffectContainer` so the glass of neighbours blends.
struct TileView: View {
    let icon: String
    let title: String
    let state: String
    let isOn: Bool
    /// A switch the user asked for is in flight: a real spinner.
    let busy: Bool
    let layout: HomeLayout
    /// The status colour of an item that is on (its stripe, icon and well), for the current phase.
    let tint: Color
    /// Battery level as a fraction of full; nil hides the battery reading.
    var battery: Double? = nil
    /// True when the item cannot be reached: its state shows in red on dimmed glass.
    var offline: Bool = false
    /// True for a quiet device on a room page: its content dims like an offline tile, but its words
    /// keep their own colour (gone quiet is a known state, not a fault).
    var dimmed: Bool = false
    /// True when the user marked the item Keep on: a small lock sits beside the state words.
    var keptOn: Bool = false
    /// True when the state words report a problem (a light that cannot be reached): red, semibold,
    /// without dimming the tile.
    var problem: Bool = false
    /// True while a reading is pending behind the last known state: a small static mark, no spinner.
    var updating: Bool = false
    /// An SF Symbol drawn before the state words in the secondary style: the path the reading came
    /// by (heard over Bluetooth) or its loss (no signal). Nil for most tiles.
    var stateGlyph: String? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var m: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }
    private var glass: GlowTheme.Metrics.Glass { GlowTheme.metrics.glass }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.radius) }

    /// A reachable item that is on takes the light stripe; every tile is glass.
    private var lit: Bool { isOn && !offline }

    /// The words take the system's own foreground styles, so the glass keeps them readable in
    /// whatever Liquid Glass setting is on; only a lit icon takes the status colour (`litIcon`).
    private var nameInk: Color { .primary }
    private var stateInk: Color { .secondary }

    var body: some View {
        // The glass is the face's own (not a background): inside a `GlassEffectContainer` a glass
        // background is drawn over the tile's words. The stripe is part of that content too: drawn
        // over the glass it is blurred into it (2026-12-16, real Mac build).
        // Offline (and a quiet tile on a room page) dims the content, never the glass: the system's
        // glass is drawn the same on every tile, and a faded glass no longer reads as glass.
        face.lightStripe(lit ? tint : nil)
            .opacity(offline || dimmed ? glass.dimmedOpacity : 1)
            .glowGlass(in: shape, interactive: true)
            .contentShape(shape)
            .stateMotion(value: lit)
    }

    private var face: some View {
        HStack(spacing: m.contentSpacing) {
            Image(systemName: icon)
                .font(GlowTheme.font(m.glyphSize))
                .glowSquare(m.iconSize)
                .litIcon(lit ? tint : nil)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(GlowTheme.font(m.nameSize, .semibold))
                    .foregroundStyle(nameInk)
                    .lineLimit(m.nameLines)
                    .fixedSize(horizontal: false, vertical: true)
                stateLine
                if let battery { batteryLabel(battery) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if busy {
                ProgressView().tint(nameInk)
            } else if updating {
                Image(systemName: m.updatingSymbol)
                    .font(GlowTheme.font(m.updatingGlyphSize, .semibold))
                    .foregroundStyle(stateInk)
                    .opacity(m.updatingOpacity)
                    .accessibilityLabel(Text("briturn.updating"))
            }
        }
        // Every tile keeps the stripe's room, so the words never move when the item switches.
        .padding(.leading, m.horizontalPadding + m.stripeGap)
        .padding(.trailing, m.horizontalPadding)
        .padding(.vertical, m.verticalPadding)
        // Grows to the row's height, so the tiles of a row match the tallest (`EqualHeightGrid`).
        .frame(maxWidth: .infinity, minHeight: m.minHeight, maxHeight: .infinity, alignment: .leading)
    }

    /// The state words: the system's secondary on glass, red when the item is unreachable.
    private var stateLine: some View {
        HStack(spacing: m.pillSpacing) {
            if let stateGlyph {
                Image(systemName: stateGlyph)
                    .font(GlowTheme.font(m.reachGlyphSize, .semibold))
                    .foregroundStyle(stateInk)
                    .accessibilityHidden(true)
            }
            Text(state)
                // Semibold when offline: thin red strokes wash out on the dimmed glass.
                .font(GlowTheme.font(m.stateSize, offline || problem ? .semibold : .regular))
                .foregroundStyle(offline || problem ? Color.glow(.dangerText) : stateInk)
                .lineLimit(m.nameLines)
            if keptOn {
                Image(systemName: m.keepOnSymbol)
                    .font(GlowTheme.font(m.keepOnGlyphSize, .semibold))
                    .foregroundStyle(stateInk)
                    .accessibilityLabel(Text("tile.keepOn"))
            }
        }
    }

    // MARK: Battery

    /// The level as a percent with the configured symbol; at or below `batteryLowPercent` it
    /// becomes an amber pill.
    @ViewBuilder private func batteryLabel(_ level: Double) -> some View {
        let low = layout.batteryLowPercent.map { level * 100 <= Double($0) } ?? false
        let symbol = low ? (layout.batteryLowIcon ?? layout.batteryIcon) : layout.batteryIcon
        let text = Text(level, format: .percent.precision(.fractionLength(0)))
        Group {
            if low {
                GlowPill(symbol: symbol, fill: .warnFill, ink: .warnText) { text }
            } else {
                HStack(spacing: m.pillSpacing) {
                    if let symbol { Image(systemName: symbol) }
                    text
                }
                .font(GlowTheme.font(m.stateSize, .regular))
                .foregroundStyle(stateInk)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("tile.battery \(text)"))
    }
}

/// A small capsule with an optional symbol and words in a status colour pair: danger (offline) or
/// warn (low battery). Status colours appear only here, never as a tile fill.
struct GlowPill<Label: View>: View {
    let symbol: String?
    let fill: GlowTheme.Token
    let ink: GlowTheme.Token
    @ViewBuilder let label: () -> Label

    private var m: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }

    var body: some View {
        HStack(spacing: m.pillSpacing) {
            if let symbol { Image(systemName: symbol).font(GlowTheme.font(m.pillGlyphSize, .heavy)) }
            label()
        }
        .font(GlowTheme.font(m.pillSize, .heavy))
        .foregroundStyle(Color.glow(ink))
        .padding(.horizontal, m.pillHorizontalPadding)
        .glowMinHeight(m.pillHeight)
        .background(Color.glow(fill), in: Capsule())
    }
}
