// One device or light-group tile of the Mac window, the iPad tile at a fixed size (MacTheme.plist
// `Glow.tile`): icon, name, state line (battery beside it), and the device's own control along the
// bottom. Every tile is glass, as on the iPad: ON adds a light stripe along the leading edge and the
// icon in the item's status colour on a tinted well; an item that cannot be reached is dimmed glass
// with its state in red. The icon is the power switch; a click anywhere
// else selects the tile and opens its details. Day tiles are light glass, Night tiles dark glass.
import AppKit
import SwiftUI
import MyHomeCore
import BriturnCloud
import HomeReach

/// A titled section of tiles: the header in light words on the wallpaper, then fixed-size tiles that
/// wrap left to right with the configured gap. The tiles never change size; a narrower page wraps
/// them, the details panel never does (it grows the window instead).
struct HomeTilesSection: View {
    let title: String
    var detail: String?
    let entries: [HomeEntry]
    @Binding var selectedID: String?
    var onSelect: () -> Void = {}
    var dimsQuiet = false
    /// Drawn between the header and the tiles.
    var accessory: HomeBrightnessBar?

    var body: some View {
        let tile = MacTheme.look?.tile
        let width = CGFloat(tile?.width ?? 0)
        let spacing = CGFloat(tile?.spacing ?? 0)
        VStack(alignment: .leading, spacing: spacing) {
            HomeSectionHeader(title: title, detail: detail)
                .font(.subheadline.weight(.semibold))
                .homeWallpaperText()
            accessory
            // One container per grid, as the iPad: the glass of neighbouring tiles blends.
            GlassEffectContainer {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: spacing, alignment: .topLeading)],
                          alignment: .leading, spacing: spacing) {
                    ForEach(entries) { entry in
                        HomeTileView(entry: entry, selected: selectedID == entry.id, dimsQuiet: dimsQuiet) {
                            selectedID = entry.id
                            onSelect()
                        }
                    }
                }
            }
        }
    }
}

struct HomeTileView: View {
    @EnvironmentObject private var store: DeviceStore
    @ObservedObject private var clock = DayPhaseClock.shared
    let entry: HomeEntry
    let selected: Bool
    /// A room or type page: a quiet device's tile is dimmed there (Overview shows it as usual).
    var dimsQuiet = false
    let select: () -> Void

    private var look: MacGlowLook? { MacTheme.look }
    private var radius: Double { look?.tile.radius ?? 0 }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    private var title: String { store.title(for: entry) }
    private var state: HomeRowState { store.rowState(for: entry) }
    private var unavailable: Bool { state == .unavailable }
    private var device: Device? { entry.device }
    private var isCurtain: Bool { device?.kind == .curtain }
    /// The icon toggles only a confirmed value (a plain Tuya device); otherwise it selects the tile.
    private var iconToggles: Bool { device.map { store.tileIconToggles($0) } ?? true }
    /// A reachable item that is on (a curtain: open) takes the light stripe; every tile is glass.
    private var lit: Bool { switch state { case .lit, .on: return true; default: return false } }
    /// Whether the icon switches the item: lights, plugs, fans, KEF; not curtains, Cast or sensors.
    private var switchable: Bool {
        guard let device else { return true }
        if isCurtain || store.isCast(device) { return false }
        if let first = device.spec?["1"] { return first.type.lowercased() == "boolean" }
        return true
    }

    var body: some View {
        face
            .frame(width: look.map { CGFloat($0.tile.width) }, height: look.map { CGFloat($0.tile.height) }, alignment: .topLeading)
            // The stripe is part of the glass's content, as the words are: drawn over the glass it is
            // blurred into it (2026-12-16, real build).
            .overlay { if lit, let look { HomeLightStripe(colour: tint, look: look, night: night) } }
            // An unavailable tile (and a quiet one on a room page, its words in their own colour)
            // dims its content, never the glass: the system's glass is drawn the same on every
            // tile, and a faded glass no longer reads as glass.
            .opacity(unavailable || (dimsQuiet && store.isQuiet(entry)) ? (look?.glass.dimmedOpacity ?? 1) : 1)
            .homeGlass(in: shape, interactive: true)
            .overlay { if selected { shape.strokeBorder(Color.accentColor, lineWidth: TileMetrics.selectionWidth) } }
            .contentShape(shape)
            .onTapGesture(perform: select)
            .homeTileMenu(entry, select: select)
            .environment(\.colorScheme, night ? .dark : .light)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityAction(named: Text(TileMetrics.selectActionName), select)
            // Pressing the tile (VoiceOver, keyboard access, automation) selects it, as a click does.
            .accessibilityAction(.default, select)
    }

    // MARK: Face

    private var face: some View {
        VStack(alignment: .leading, spacing: 0) {
            icon
            Text(title)
                .font(.system(size: TileMetrics.nameSize, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.top, TileMetrics.nameTop)
            stateLine.padding(.top, TileMetrics.stateTop)
            Spacer(minLength: 0)
            control.disabled(unavailable)
                .environment(\.homeSliderLook, sliderLook)
                .environment(\.homeSegmentLook, look.map { .glass($0, phase: clock.phase) })
        }
        // Every tile keeps the stripe's room, so the words never move when the item switches.
        .padding(.leading, TileMetrics.horizontalPadding + TileMetrics.stripeGap)
        .padding(.trailing, TileMetrics.horizontalPadding)
        .padding(.vertical, TileMetrics.verticalPadding)
    }

    @ViewBuilder
    private var icon: some View {
        let systemName = entry.isLight ? "lightbulb.fill" : (device?.kind.iconName ?? "lightbulb.fill")
        let glyph = Image(systemName: systemName)
            .font(.system(size: TileMetrics.glyphSize, weight: .semibold))
            // Lit: the glyph in the contrast ink on a solid circle of the status colour, readable on
            // dark and light glass alike (iPad `litIcon`).
            .foregroundStyle(lit ? AnyShapeStyle(tint.contrastInk) : AnyShapeStyle(.primary))
            .frame(width: TileMetrics.iconSize, height: TileMetrics.iconSize)
            .background(Circle().fill(lit ? AnyShapeStyle(tint) : AnyShapeStyle(.quaternary)))
        if switchable && !unavailable {
            // A device whose value is not confirmed never toggles from the tile (R4): the click opens its
            // panel, where Turn on and Turn off are separate buttons.
            Button { if iconToggles { store.setPower(entry, !store.isOn(entry)) } else { select() } } label: { glyph }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(iconToggles ? (store.isOn(entry) ? "On" : "Off") : ReachText(.unknown).string)
                .accessibilityAddTraits(iconToggles ? [.isToggle] : [])
                .help(iconToggles ? (store.isOn(entry) ? "Turn off" : "Turn on") : TileMetrics.selectActionName)
        } else {
            glyph.accessibilityHidden(true)
        }
    }

    private var stateLine: some View {
        HStack(spacing: TileMetrics.stateSpacing) {
            Text(store.subtitle(for: entry))
                .font(.system(size: TileMetrics.stateSize, weight: unavailable || problem ? .semibold : .regular))
                .foregroundStyle(stateStyle)
                .lineLimit(1)
            if !unavailable, let percent = device.flatMap({ store.batteryPercent($0) }) {
                HomeBatteryLabel(percent: percent, ink: .homeGlassSubtext).font(.system(size: TileMetrics.stateSize))
            }
        }
    }

    /// A light group with some lights unreachable: its state words ("1 of 2 offline") read red, the
    /// tile is not dimmed (iPad `problem`).
    private var problem: Bool { entry.isLightGroup && entry.members.contains { store.isUnavailable($0) } }

    private var stateStyle: AnyShapeStyle {
        if unavailable || problem, let danger = look?.dangerText {
            return AnyShapeStyle((clock.phase == .day ? danger.light : danger.dark).color)
        }
        return AnyShapeStyle(.homeGlassSubtext)
    }

    /// Night glass (dark words) unless it is Day; no phase (no day hours set) draws as Night.
    private var night: Bool { clock.phase != .day }

    /// The status colour of an item that is on (its stripe, icon circle and slider fill): a lit
    /// light's own colour, else its type's colour, raw in both phases (iPad `statusColour`). Liquid
    /// Glass adapts to the wallpaper behind it, so one Day window holds dark and light glass, and a
    /// colour darkened for light glass turned muddy on the dark (2026-12-16, real build).
    private var tint: Color {
        let kind = entry.isLight ? DeviceKind.light : (device?.kind ?? .light)
        if case .lit(let colour) = state, let rgb = colour.rgb { return GlowLook.color(rgb) }
        return kind.statusColour
    }

    /// The inline slider's colours: the phase's glass track, filled in the status colour while the
    /// item is on.
    private var sliderLook: HomeSliderLook? {
        guard let look else { return nil }
        let glass = HomeSliderLook.glass(look, phase: clock.phase)
        return lit ? HomeSliderLook(track: glass.track, fill: tint) : glass
    }

    // MARK: Control

    /// The slider width that fills the tile: its inner width less the readout beside the slider.
    private var sliderWidth: CGFloat {
        CGFloat(look?.tile.width ?? 0) - 2 * TileMetrics.horizontalPadding - TileMetrics.readoutWidth - TileMetrics.readoutGap
    }

    @ViewBuilder
    private var control: some View {
        if entry.isLight {
            if store.hasBrightness(entry) {
                HomeLevelSlider(value: store.brightnessLevel(for: entry),
                                range: entry.isBriturn ? LitBrightness.sliderRange : DeviceState.brightnessRange,
                                width: sliderWidth, active: store.isOn(entry), label: "\(title) brightness",
                                text: { homePercent(entry.isBriturn ? $0 : $0 / 10) }) { store.commitBrightness(entry, $0) }
            }
        } else if let device {
            let state = store.state(for: device)
            if store.isKEF(device) {
                HomeKEFControl(device: device, showsSwitch: false, sliderWidth: sliderWidth)
            } else if store.isCast(device) {
                HomeCastControl(device: device, sliderWidth: sliderWidth)
            } else if device.kind == .curtain {
                HomeCurtainControl(device: device, state: state)
            } else if device.kind == .fan {
                HomeFanControl(device: device, state: state, showsSwitch: false, sliderWidth: sliderWidth)
            }
        }
    }
}

/// Tile layout in points: the board's tile (232 × 136, set in MacTheme.plist) laid out inside.
/// The tile's inner layout from MacTheme.plist `Glow.macTile` (tiles are drawn only when the look
/// is configured, so a missing look never reaches these).
enum TileMetrics {
    private static func value(_ read: (MacGlowLook.MacTile) -> Double) -> CGFloat {
        CGFloat(MacTheme.look.map { read($0.macTile) } ?? 0)
    }
    static var horizontalPadding: CGFloat { value(\.horizontalPadding) }
    static var verticalPadding: CGFloat { value(\.verticalPadding) }
    static var iconSize: CGFloat { value(\.iconSize) }
    static var glyphSize: CGFloat { value(\.glyphSize) }
    static var nameSize: CGFloat { value(\.nameSize) }
    static var nameTop: CGFloat { value(\.nameTop) }
    static var stateSize: CGFloat { value(\.stateSize) }
    static var stateTop: CGFloat { value(\.stateTop) }
    static var stateSpacing: CGFloat { value(\.stateSpacing) }
    static var readoutWidth: CGFloat { value(\.readoutWidth) }
    static var readoutGap: CGFloat { value(\.readoutGap) }
    static var selectionWidth: CGFloat { value(\.selectionWidth) }
    /// The extra leading room every tile keeps for the light stripe (MacTheme.plist `Glow.tile`).
    static var stripeGap: CGFloat { CGFloat(MacTheme.look?.tile.stripeGap ?? 0) }
    static let selectActionName = "Show details"
}

/// The light stripe of a tile that is on (iPad `LightStripe`): a slim capsule along the glass card's
/// leading edge in the status colour, glowing at Night; by Day a thin dark edge keeps a pale colour
/// visible on the light glass. Part of the card's content BEFORE the glass, as the words are: a
/// background is painted over by the glass, and an overlay after it is blurred into it. Sizes:
/// MacTheme.plist `Glow.tile`.
struct HomeLightStripe: View {
    let colour: Color
    let look: MacGlowLook
    let night: Bool

    var body: some View {
        let t = look.tile
        Capsule()
            .fill(colour)
            .overlay {
                if !night {
                    Capsule().strokeBorder(look.ink.color.opacity(t.stripeEdgeDayOpacity), lineWidth: CGFloat(t.stripeEdgeWidth))
                }
            }
            .frame(width: CGFloat(t.stripeWidth))
            .shadow(color: colour.opacity(night ? t.stripeGlowNightOpacity : t.stripeGlowDayOpacity),
                    radius: MacGlowLook.radius(forBlur: t.stripeGlowBlur))
            .padding(.vertical, CGFloat(t.stripeVerticalInset))
            .padding(.leading, CGFloat(t.stripeInset))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension DeviceKind {
    /// The configured colour of this type, as an item of it that is on draws it (tile stripe and icon
    /// circle, room-card and details badges); the accent when no look is configured.
    var statusColour: Color { MacTheme.look.map { $0.colourName(forKind: rawValue).color } ?? .accentColor }
}

extension MacColourName {
    var color: Color {
        switch self {
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .mint: return .mint
        case .teal: return .teal
        case .cyan: return .cyan
        case .blue: return .blue
        case .indigo: return .indigo
        case .purple: return .purple
        case .pink: return .pink
        case .brown: return .brown
        case .gray: return .gray
        }
    }
}

extension Color {
    /// White or black, whichever reads better on this colour (iPad `LightTint.foreground(on:)`).
    var contrastInk: Color {
        guard let rgb else { return .primary }
        return rgb.prefersWhiteForeground ? .white : .black
    }

    /// The colour's sRGB channels, for a lit light's colour.
    var rgb: BriturnRGB? {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        return BriturnRGB(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))
    }
}
