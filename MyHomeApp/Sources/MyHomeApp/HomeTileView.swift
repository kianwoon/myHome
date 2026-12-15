// One device or light-group tile of the Mac window, the iPad tile at a fixed size (MacTheme.plist
// `Glow.tile`): icon, name, state line (battery beside it), and the device's own control along the
// bottom. ON is the iPad's near-white card with black words; OFF is glass; an item that cannot be
// reached is dimmed glass with its state in red. The icon is the power switch; a click anywhere
// else selects the tile and opens its details. Day tiles are light glass, Night tiles dark glass.
import AppKit
import SwiftUI
import MyHomeCore
import BriturnCloud

/// A titled section of tiles: the header in light words on the wallpaper, then fixed-size tiles that
/// wrap left to right with the configured gap. The tiles never change size; a narrower page wraps
/// them, the details panel never does (it grows the window instead).
struct HomeTilesSection: View {
    let title: String
    var detail: String?
    let entries: [HomeEntry]
    @Binding var selectedID: String?
    var onSelect: () -> Void = {}

    var body: some View {
        let tile = MacTheme.look?.tile
        let width = CGFloat(tile?.width ?? 0)
        let spacing = CGFloat(tile?.spacing ?? 0)
        VStack(alignment: .leading, spacing: spacing) {
            HomeSectionHeader(title: title, detail: detail)
                .font(.subheadline.weight(.semibold))
                .homeWallpaperText()
            // One container per grid, as the iPad: the glass of neighbouring tiles blends.
            GlassEffectContainer {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: spacing, alignment: .topLeading)],
                          alignment: .leading, spacing: spacing) {
                    ForEach(entries) { entry in
                        HomeTileView(entry: entry, selected: selectedID == entry.id) {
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
    let select: () -> Void

    private var look: MacGlowLook? { MacTheme.look }
    private var radius: Double { look?.tile.radius ?? 0 }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    private var title: String { store.title(for: entry) }
    private var state: HomeRowState { store.rowState(for: entry) }
    private var unavailable: Bool { state == .unavailable }
    private var device: Device? { entry.device }
    private var isCurtain: Bool { device?.kind == .curtain }
    /// A reachable item that is on (a curtain: open) takes the white card; everything else is glass.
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
            .modifier(TileSurface(lit: lit && look != nil, shape: shape) { litFill })
            .opacity(unavailable ? (look?.glass.dimmedOpacity ?? 1) : 1)
            .overlay { if selected { shape.strokeBorder(Color.accentColor, lineWidth: TileMetrics.selectionWidth) } }
            .contentShape(shape)
            .onTapGesture(perform: select)
            .homeTileMenu(entry, select: select)
            .environment(\.colorScheme, lit || clock.phase == .day ? .light : .dark)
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
                .foregroundStyle(lit ? AnyShapeStyle(look?.ink.color ?? .primary) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .padding(.top, TileMetrics.nameTop)
            stateLine.padding(.top, TileMetrics.stateTop)
            Spacer(minLength: 0)
            control.disabled(unavailable)
                .environment(\.homeSliderLook, sliderLook)
                .environment(\.homeSegmentLook, look.map { lit ? .lit($0) : .glass($0, phase: clock.phase) })
        }
        .padding(.horizontal, TileMetrics.horizontalPadding)
        .padding(.vertical, TileMetrics.verticalPadding)
    }

    @ViewBuilder
    private var icon: some View {
        let systemName = entry.isLight ? "lightbulb.fill" : (device?.kind.iconName ?? "lightbulb.fill")
        let glyph = Image(systemName: systemName)
            .font(.system(size: TileMetrics.glyphSize, weight: .semibold))
            .foregroundStyle(lit ? AnyShapeStyle(tint) : AnyShapeStyle(.primary))
            .frame(width: TileMetrics.iconSize, height: TileMetrics.iconSize)
            .background(Circle().fill(lit ? AnyShapeStyle((look?.ink.color ?? .black).opacity(TileMetrics.litIconWell))
                                          : AnyShapeStyle(.quaternary)))
        if switchable && !unavailable {
            Button { store.setPower(entry, !store.isOn(entry)) } label: { glyph }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(store.isOn(entry) ? "On" : "Off")
                .accessibilityAddTraits(.isToggle)
                .help(store.isOn(entry) ? "Turn off" : "Turn on")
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
                HomeBatteryLabel(percent: percent).font(.system(size: TileMetrics.stateSize))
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
        if lit, let look { return AnyShapeStyle(look.tileSubtext.color) }
        return AnyShapeStyle(.secondary)
    }

    /// The colour of an icon that is on: a lit light's own colour, else its type's colour, both made
    /// legible on the white card (iPad `iconColour`).
    private var tint: Color {
        guard let look else { return .accentColor }
        if case .lit(let colour) = state, let rgb = colour.rgb { return GlowLook.color(look.legible(rgb)) }
        let kind = entry.isLight ? DeviceKind.light : (device?.kind ?? .light)
        return look.colourName(forKind: kind.rawValue).color.legible(on: look)
    }

    /// The inline slider's colours (board): on a lit tile, filled in its type's colour; a lit light
    /// in its own colour made legible on the white card, as its icon is (no board draws a lit light,
    /// and a white light's raw colour would vanish on the card); on glass, the phase's track.
    private var sliderLook: HomeSliderLook? {
        guard let look else { return nil }
        guard lit else { return .glass(look, phase: clock.phase) }
        if case .lit(let colour) = state, let rgb = colour.rgb { return .lit(look, fill: GlowLook.color(look.legible(rgb))) }
        let kind = entry.isLight ? DeviceKind.light : (device?.kind ?? .light)
        return .lit(look, fill: look.colourName(forKind: kind.rawValue).color)
    }

    /// The white card of a lit tile.
    @ViewBuilder
    private var litFill: some View {
        if let look {
            shape.fill(look.paper.color.opacity(look.tile.onFillOpacity))
                .shadow(color: look.ink.color.opacity(look.tile.onShadowOpacity),
                        radius: MacGlowLook.radius(forBlur: look.tile.onShadowBlur), x: 0, y: look.tile.onShadowOffsetY)
        }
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
                                range: entry.isBriturn ? 0...100 : DeviceState.brightnessRange,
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
    /// The faint dark well behind a lit icon on the white card (an opacity).
    static var litIconWell: Double { Double(value(\.litIconWell)) }
    static let selectActionName = "Show details"
}

private extension MacColourName {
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

private extension Color {
    /// The colour resolved in light appearance (a system colour is otherwise its pale dark variant),
    /// made legible on the white card.
    func legible(on look: MacGlowLook) -> Color {
        var light = EnvironmentValues()
        light.colorScheme = .light
        let resolved = resolve(in: light)
        let rgb = BriturnRGB(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
        return GlowLook.color(look.legible(rgb))
    }

    /// The colour's sRGB channels, for a lit light's colour.
    var rgb: BriturnRGB? {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        return BriturnRGB(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))
    }
}
