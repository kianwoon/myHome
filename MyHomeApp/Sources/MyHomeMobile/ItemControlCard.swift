import CastControl
import HomeReach
import KEFControl
import SwiftUI

/// The card a touch-and-hold on a tile opens (like Apple's Home app): the item's header with a big
/// power button, its main controls, then every action the tile's old long-press menu had, as glass
/// rows. Built from the existing control views (`BriturnLightPage` embedded, `DatapointRow`,
/// `GroupLightRow`) and the same model calls; no protocol code of its own. Everything a row opens
/// (pages, editors, alerts, confirmations) hangs off the card itself, since the tile behind it
/// cannot present while the card is up.
struct ItemControlCard: View {
    @ObservedObject var context: HomeContext
    /// The item as the tile had it; `current` re-reads it so the card follows refreshes.
    let item: HomeItem
    let layout: HomeLayout
    @Environment(\.dismiss) var dismiss
    @State var showGroupEditor = false
    @State var showSpeaker = false
    @State var showCast = false
    /// The light "Remove & reset…" was chosen for (any light of the tile, grouped or not).
    @State var resetTarget: String?
    /// The Tuya device "Remove…" was chosen for.
    @State var removeTarget: String?
    /// The light "Rename" was chosen for.
    @State var renameTarget: String?
    /// The power button would turn off a Keep-on item: asking first.
    @State var confirmKeptOff = false

    var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }
    var current: HomeItem { context.item(key: item.key) ?? item }

    var body: some View {
        NavigationStack {
            List {
                headerSection
                controlsSection
                lightsSection
                actionsSection
                lightActionsSection
            }
            .glowForm()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("accounts.done") { dismiss() }
                }
            }
            .lightRenameAlert(model: context.briturn, target: $renameTarget)
            .keepOnOffDialog(context: context, item: current, isPresented: $confirmKeptOff)
            .confirmationDialog("menu.removeDevice.confirm", isPresented: removeConfirming, titleVisibility: .visible) {
                Button("menu.removeDevice.action", role: .destructive) { remove(wipe: false) }
                Button("menu.removeDevice.wipe", role: .destructive) { remove(wipe: true) }
            } message: {
                Text("menu.removeDevice.message")
            }
            .confirmationDialog("menu.removeReset.confirm", isPresented: resetConfirming, titleVisibility: .visible) {
                Button("menu.removeReset.action", role: .destructive) {
                    if let id = resetTarget { Task { _ = await context.briturn.resetLight(id: id) } }
                    resetTarget = nil
                }
            }
            .sheet(isPresented: $showSpeaker) {
                if case .speaker(let record) = item { SpeakerPage(context: context, id: record.id) }
            }
            .sheet(isPresented: $showCast) {
                if case .cast(let record) = item { CastPage(context: context, id: record.id) }
            }
            .sheet(isPresented: $showGroupEditor) {
                // Offered only with `canGroupLights` and a non-empty group, which the editor's model needs.
                if case .lights(let group) = current, context.briturn.canGroupLights, !group.rows.isEmpty {
                    BriturnGroupEditorView(briturn: context.briturn, group: group, lightSymbol: layout.lightGroupIcon)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .switchHaptics(context: context, key: item.key)
    }

    // MARK: - Header

    private var lit: Bool { context.isLit(current, layout: layout) }

    /// Whether the header carries a power button: the item has an on/off state to switch.
    private var hasPower: Bool {
        switch current {
        case .cast: return false
        case .device(let row): return context.deviceModel(row)?.powerControl != nil
        case .lights(let group): return !group.controllable.isEmpty
        case .speaker: return true
        }
    }

    private var headerSection: some View {
        GlowSection {
            HStack(spacing: tile.contentSpacing) {
                Image(systemName: layout.icon(for: current))
                    .font(GlowTheme.font(tile.glyphSize))
                    .foregroundStyle(.primary)
                    .glowSquare(tile.cardIconSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(current.title)
                        .font(GlowTheme.font(tile.nameSize, .semibold))
                        .lineLimit(tile.nameLines)
                    Text(context.stateText(current, layout: layout))
                        .font(GlowTheme.font(tile.stateSize, .regular))
                        .foregroundStyle(problem ? Color.glow(.dangerText) : Color.glassSubtext)
                        .lineLimit(tile.nameLines)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if hasPower, !showsOnOffButtons { powerButton }
            }
            if showsOnOffButtons { onOffButtons }
        }
    }

    /// A Tuya device whose power is not live shows Turn on and Turn off, never a switch at a guessed
    /// position (R4): a blind toggle could switch a heater the wrong way.
    private var showsOnOffButtons: Bool {
        guard case .device = current, hasPower else { return false }
        return context.tileTapAction(current) == .openDetails
    }

    private var onOffButtons: some View {
        HStack(spacing: tile.contentSpacing) {
            ForEach([true, false], id: \.self) { value in
                Button { switchPower(to: value) } label: {
                    Text(ReachText(value ? .turnOn : .turnOff).string)
                        .font(GlowTheme.font(tile.stateSize, .semibold))
                        .frame(maxWidth: .infinity)
                        .glowMinHeight(tile.cardPowerSize)
                        .glowGlassFill(in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(context.isBusy(current))
            }
        }
    }

    /// Offline, or a light that cannot be reached: the state words are red.
    private var problem: Bool {
        if context.isOffline(current) { return true }
        if case .lights(let group) = current { return group.tileProblem != nil }
        return false
    }

    /// Off, the system fill on the row's glass; on, a solid circle of the status colour (the tile's lit icon).
    @ViewBuilder private var powerButton: some View {
        let size = tile.cardPowerSize
        let on = context.isOn(current) == true
        let disabled = !context.canToggle(current) || context.isBusy(current)
        // (A Tuya device is never disabled for being unreachable: `canToggle` only asks for a power control.)
        let colour = lit ? context.statusColour(current, layout: layout) : nil
        Button(action: togglePower) {
            Image(systemName: "power")
                .font(GlowTheme.font(tile.cardPowerGlyph, .semibold))
                .glowSquare(size)
                .litIcon(colour)
                .glowGlassFill(in: Circle(), active: colour == nil)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .stateMotion(value: lit)
        .accessibilityLabel("briturn.control.power")
        .accessibilityValue(Text(context.stateText(current, layout: layout)))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// Off asks first for a Keep-on item (the tile's confirmation); on goes straight through.
    private func togglePower() {
        // A Tuya device flips only a value that is live right now (re-read at the tap, not as drawn): a value
        // that has aged out sends nothing, and the card redraws into Turn on / Turn off (R4).
        if case .device = current {
            guard let live = context.isOn(current) else { return }
            switchPower(to: !live)
            return
        }
        switchPower(to: !(context.isOn(current) ?? false))
    }

    private func switchPower(to value: Bool) {
        let target = current
        if !value, context.isKeptOn(target) { confirmKeptOff = true; return }
        Task { await context.userSwitch(target, value) }
    }

    // MARK: - Controls by kind

    @ViewBuilder private var controlsSection: some View {
        switch current {
        case .lights(let group):
            if group.supportsBrightness || group.supportsWhite || group.supportsColour {
                Section {
                    BriturnLightPage(model: context.briturn, target: .group(group.id), embedded: true)
                        .padding(.vertical, tile.verticalPadding)
                        .listRowBackground(Rectangle().fill(Color.glow(.background)))
                }
            }
        case .device(let row):
            if let model = context.deviceModel(row) {
                if let translator = model.translator { TranslateNamesRow(translator: translator, names: model.untranslatedNames) }
                let power = model.powerControl?.dpId
                // A quick card shows settings (speed, mode, level), not extra switches: an on/off datapoint
                // other than power is often a one-shot action (a filter or counter reset) that a stray tap
                // here would fire. Those stay on the full device page.
                // An action dp (track learning) stays on the full device page too.
                let rows = model.settableDatapoints
                    .filter { $0.dpId != power && $0.kind != .boolean }
                    .prefix(tile.cardControlLimit)
                if !rows.isEmpty {
                    GlowSection {
                        ForEach(Array(rows)) { control in DatapointRow(model: model, control: control) }
                    }
                }
            }
        case .speaker:
            GlowSection {
                Button { showSpeaker = true } label: { Label("menu.controls", systemImage: "slider.horizontal.3") }
            }
        case .cast:
            GlowSection {
                Button { showCast = true } label: { Label("menu.controls", systemImage: "slider.horizontal.3") }
            }
        }
    }

    // MARK: - Removal confirmations

    var removeConfirming: Binding<Bool> {
        Binding(get: { removeTarget != nil }, set: { if !$0 { removeTarget = nil } })
    }

    var resetConfirming: Binding<Bool> {
        Binding(get: { resetTarget != nil }, set: { if !$0 { resetTarget = nil } })
    }

    private func remove(wipe: Bool) {
        if let id = removeTarget, let home = context.tuya {
            Task { _ = await home.removeDevice(id: id, wipe: wipe) }
        }
        removeTarget = nil
    }
}
