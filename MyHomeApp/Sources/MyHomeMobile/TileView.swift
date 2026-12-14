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

/// The look of one device / light-group tile (Glow, docs/glow-mockup): icon, name and state. It is
/// only a label; the caller wraps it in a Button or NavigationLink.
///
/// A lit light fills with a radial gradient of its own colour and glows; any other item that is on
/// takes the neutral on look; an item that is off is a dark card.
struct TileView: View {
    let icon: String
    let title: String
    let state: String
    let isOn: Bool
    let busy: Bool
    let layout: HomeLayout
    /// Battery level as a fraction of full; nil hides the battery reading.
    var battery: Double? = nil
    /// The colour a light that is on really shows; nil takes the neutral on look.
    var light: BriturnRGB? = nil
    /// True when the item cannot be reached: its state shows as a red badge.
    var offline: Bool = false
    /// How bright a lit light is, as a fraction of full; nil shows no level bar or percent.
    var level: Double? = nil

    private var m: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }

    /// How the tile looks; changes animate together (fill, glow, bar).
    private enum Look: Equatable {
        case lit(BriturnRGB)
        case on
        case off
    }

    private var look: Look {
        guard isOn else { return .off }
        return light.map(Look.lit) ?? .on
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.radius) }

    // MARK: Palette per look

    private var foreground: Color {
        switch look {
        case .lit: return .glow(.litText)
        case .on: return .glow(.onText)
        case .off: return .glow(.text)
        }
    }

    private var subtitle: Color {
        switch look {
        case .lit: return Color.glow(.litText).opacity(m.litSubtitleOpacity)
        case .on: return .glow(.onSubtext)
        case .off: return .glow(.textMuted)
        }
    }

    private var iconFill: Color {
        switch look {
        case .lit: return Color.glow(.paper).opacity(m.litIconOpacity)
        case .on: return Color.glow(.ink).opacity(m.onIconOpacity)
        case .off: return .glow(.control)
        }
    }

    private var iconInk: Color {
        if case .off = look { return .glow(.textMuted) }
        return foreground
    }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topRow
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: m.textSpacing) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(GlowTheme.font(m.nameSize, .heavy))
                        .lineLimit(1)
                    stateLine
                }
                levelBar
            }
        }
        .foregroundStyle(foreground)
        .padding(m.padding)
        .frame(maxWidth: .infinity, minHeight: m.height, maxHeight: m.height, alignment: .topLeading)
        .background { fill.clipShape(shape) }
        .background { glow }
        .overlay { border }
        .contentShape(shape)
        .stateMotion(value: look)
        .stateMotion(value: level)
    }

    private var topRow: some View {
        HStack(alignment: .center, spacing: 0) {
            Image(systemName: icon)
                .font(.system(size: m.glyphSize, weight: .semibold))
                .foregroundStyle(iconInk)
                .frame(width: m.iconSize, height: m.iconSize)
                .background(iconFill, in: Circle())
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            HStack(spacing: m.pillSpacing) {
                if busy { ProgressView().tint(foreground) }
                if let percent = levelPercent {
                    Text(percent).font(GlowTheme.font(m.badgeSize, .heavy).monospacedDigit())
                }
                if let battery { batteryLabel(battery) }
            }
        }
    }

    @ViewBuilder private var stateLine: some View {
        if offline {
            GlowPill(symbol: layout.offlineIcon, fill: .dangerFill, ink: .dangerText) { Text(state) }
        } else {
            Text(state)
                .font(GlowTheme.font(m.stateSize, .semibold))
                .foregroundStyle(subtitle)
                .lineLimit(1)
        }
    }

    /// The brightness of a lit light, "70%".
    private var levelPercent: String? {
        guard case .lit = look, let level else { return nil }
        return level.formatted(.percent.precision(.fractionLength(0)))
    }

    /// A thin bar at the bottom of a lit tile: the level in dark ink over a fainter track. Off and
    /// neutral tiles keep the space so every tile has the same layout.
    private var levelBar: some View {
        let lit: Bool = { if case .lit = look { return true } else { return false } }()
        return Capsule()
            .fill(lit ? Color.glow(.ink).opacity(m.trackOpacity) : .clear)
            .overlay(alignment: .leading) {
                GeometryReader { bar in
                    Capsule()
                        .fill(lit ? Color.glow(.ink).opacity(m.fillOpacity) : .clear)
                        .frame(width: bar.size.width * min(1, max(0, level ?? 0)))
                }
            }
            .frame(height: m.barHeight)
            .accessibilityHidden(true)
    }

    // MARK: Background layers

    @ViewBuilder private var fill: some View {
        switch look {
        case .lit(let rgb): LitGradient(rgb: rgb, metrics: m)
        case .on: Color.glow(.onFill)
        case .off: Color.glow(.surface)
        }
    }

    /// The coloured glow under a lit tile. CSS `box-shadow` with a negative spread: the same shape
    /// pulled in, blurred and moved down.
    @ViewBuilder private var glow: some View {
        if case .lit(let rgb) = look {
            shape
                .fill(rgb.swiftUI.opacity(m.glowOpacity))
                .padding(-m.glowSpread)
                .blur(radius: GlowTheme.radius(forBlur: m.glowBlur))
                .offset(y: m.glowOffsetY)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var border: some View {
        if case .off = look {
            shape.strokeBorder(Color.glow(.border), lineWidth: m.borderWidth)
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
                .font(GlowTheme.font(m.stateSize, .semibold))
                .foregroundStyle(subtitle)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("tile.battery \(text)"))
    }
}

/// The radial fill of a lit tile: the light's colour blended toward white at the highlight, the
/// colour itself in the middle, and blended toward black at the far edge. The gradient is an
/// ellipse wider than the tile, centred near its top-left, as the mockup's CSS.
private struct LitGradient: View {
    let rgb: BriturnRGB
    let metrics: GlowTheme.Metrics.Tile

    var body: some View {
        let paper = GlowTheme.rgb(.paper), ink = GlowTheme.rgb(.ink)
        GeometryReader { tile in
            EllipticalGradient(
                stops: [
                    .init(color: rgb.mixed(with: paper, fraction: metrics.lightMix).swiftUI, location: 0),
                    .init(color: rgb.swiftUI, location: metrics.gradientMiddle),
                    .init(color: rgb.mixed(with: ink, fraction: metrics.darkMix).swiftUI, location: 1)],
                center: UnitPoint(x: metrics.gradientCenterX / metrics.gradientRadiusX,
                                  y: metrics.gradientCenterY / metrics.gradientRadiusY),
                startRadiusFraction: 0, endRadiusFraction: 1)
                .frame(width: tile.size.width * metrics.gradientRadiusX,
                       height: tile.size.height * metrics.gradientRadiusY)
        }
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
            if let symbol { Image(systemName: symbol).font(.system(size: m.pillGlyphSize, weight: .heavy)) }
            label()
        }
        .font(GlowTheme.font(m.pillSize, .heavy))
        .foregroundStyle(Color.glow(ink))
        .padding(.horizontal, m.pillHorizontalPadding)
        .frame(height: m.pillHeight)
        .background(Color.glow(fill), in: Capsule())
    }
}
