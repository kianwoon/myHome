import CastControl
import KEFControl
import SwiftUI

/// A tile for one device, light group or speaker. Tap toggles a switchable
/// item (a device with a power control, see `PrimaryPowerRule`, or a KEF speaker);
/// a device without one opens its DeviceView, a light group opens its
/// BriturnLightPage and a Google Cast speaker (no power state) opens its CastPage. A touch held
/// on the tile opens its control card (`ItemControlCard`), which also holds everything the old
/// long-press menu had; VoiceOver reaches it through the "Show controls" action.
struct ItemTile: View {
    @ObservedObject var context: HomeContext
    let item: HomeItem
    let layout: HomeLayout
    /// Home's "On now" tiles: a tap turns the item off, whatever kind it is (the card keeps the rest).
    var turnsOff = false
    /// A room or type page: a quiet device's tile is dimmed there (Home shows it as usual).
    var dimsQuiet = false
    @State private var showCard = false
    @State private var showPage = false
    @State private var showCast = false
    @State private var showDevicePage = false
    /// A tap would turn off a Keep-on item: asking first.
    @State private var confirmKeptOff = false

    private var metrics: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }

    var body: some View {
        content
            .accessibilityAction(named: Text("tile.showControls")) { showCard = true }
            .switchHaptics(context: context, key: item.key, muted: showCard)
            .keepOnOffDialog(context: context, item: item, isPresented: $confirmKeptOff)
            .sheet(isPresented: $showCard) {
                ItemControlCard(context: context, item: item, layout: layout)
            }
            .sheet(isPresented: $showCast) {
                if case .cast(let record) = item { CastPage(context: context, id: record.id) }
            }
            .sheet(isPresented: $showPage) {
                if case .lights(let group) = item {
                    BriturnLightPage(model: context.briturn, target: .group(group.id))
                }
            }
            .navigationDestination(isPresented: $showDevicePage) {
                if case .device(let row) = item, let model = context.deviceModel(row) {
                    DeviceView(model: model, onHideFromHome: context.canHideFromHome(row)
                               ? { context.hiddenFromHome.hide(row.id); showDevicePage = false } : nil)
                }
            }
    }

    private var label: TileView {
        TileView(icon: layout.icon(for: item), title: item.title, state: context.stateText(item, layout: layout),
                 isOn: context.isLit(item, layout: layout), busy: context.isBusy(item), layout: layout,
                 tint: context.statusColour(item, layout: layout), battery: batteryLevel, offline: isOffline,
                 dimmed: dimsQuiet && context.isQuiet(item),
                 keptOn: context.isKeptOn(item) && context.canKeepOn(item), problem: hasLightProblem,
                 updating: isUpdating, stateGlyph: stateGlyph)
    }

    /// One touch owner for the tile: a short tap runs `action`, a held touch opens the card.
    private func tileButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { label }
            .buttonStyle(TileButtonStyle(holdSeconds: metrics.longPressSeconds) { showCard = true })
    }

    /// A light group with a light that cannot be reached: its state words are red (the tile itself
    /// keeps its light stripe while anything is on).
    private var hasLightProblem: Bool {
        if case .lights(let group) = item { return group.tileProblem != nil }
        return false
    }

    /// A tap that turns `item` off asks first when it is Keep on; turning on never asks.
    private func tapSwitch(to value: Bool) {
        if !value, context.isKeptOn(item) { confirmKeptOff = true; return }
        Task { await context.userSwitch(item, value) }
    }

    /// Unreachable, where the state text reads "Offline" (`HomeContext.isOffline`).
    private var isOffline: Bool { context.isOffline(item) }

    /// A device's last battery reading, kept while it reads offline (battery devices sleep).
    private var batteryLevel: Double? {
        guard case .device(let row) = item else { return nil }
        return context.deviceModel(row)?.batteryLevel
    }

    /// A light group still showing its launch-cache readings (a last known state to mark as updating;
    /// with none, the state line reads "Checking…" and shows no mark).
    private var isUpdating: Bool {
        if case .lights(let group) = item { return group.isStale && group.knownCount > 0 }
        return false
    }

    @ViewBuilder private var content: some View {
        if turnsOff {
            tileButton {
                guard !context.isBusy(item) else { return }
                tapSwitch(to: false)
            }
        } else {
            tapContent
        }
    }

    @ViewBuilder private var tapContent: some View {
        switch item {
        case .device(let row):
            if let model = context.deviceModel(row), model.powerControl == nil {
                tileButton { showDevicePage = true }
            } else {
                toggleButton
            }
        case .lights:
            tileButton { showPage = true }
        case .speaker:
            toggleButton
        case .cast:
            tileButton { showCast = true }
        }
    }

    /// The switch is guarded in the action, not by `.disabled`: a busy or unreachable tile must
    /// still open its card on a hold.
    private var toggleButton: some View {
        tileButton {
            // A Tuya device whose value is not live is never toggled blind (R4): the tap opens its page.
            if case .device = item, context.tileTapAction(item) == .openDetails { showDevicePage = true; return }
            guard context.canToggle(item), !context.isBusy(item) else { return }
            tapSwitch(to: !(context.isOn(item) ?? false))
        }
    }

    /// The glyph beside a Tuya tile's status words (Bluetooth while heard, no signal when not answering).
    private var stateGlyph: String? {
        guard case .device(let row) = item, let glyph = context.reachGlyph(row) else { return nil }
        switch glyph {
        case .bluetooth: return metrics.bluetoothSymbol
        case .noSignal: return metrics.noSignalSymbol
        }
    }
}
