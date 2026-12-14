import CastControl
import KEFControl
import SwiftUI

/// A tile for one device, light group or speaker. Tap toggles a switchable
/// item (a device with a power control, see `PrimaryPowerRule`, or a KEF speaker);
/// a device without one opens its DeviceView, a light group opens its
/// BriturnLightPage and a Google Cast speaker (no power state) opens its CastPage. Long-press opens a menu: favorite, a device's or
/// speaker's full controls, and for a light group the light list and Room.
struct ItemTile: View {
    @ObservedObject var context: HomeContext
    let item: HomeItem
    let layout: HomeLayout
    /// Home's "On now" tiles: a tap turns the item off, whatever kind it is (the menu keeps the rest).
    var turnsOff = false
    @State private var showLights = false
    @State private var showGroupEditor = false
    @State private var showControls = false
    @State private var showPage = false
    @State private var showSpeaker = false
    @State private var showCast = false
    /// The light "Remove & reset…" was chosen for (any light of the tile, grouped or not).
    @State private var resetTarget: String?
    /// The Tuya device "Remove…" was chosen for.
    @State private var removeTarget: String?
    /// The light "Rename" was chosen for.
    @State private var renameTarget: String?
    /// A tap would turn off a Keep-on item: asking first.
    @State private var confirmKeptOff = false

    var body: some View {
        content
            .contextMenu { menu }
            .lightRenameAlert(model: context.briturn, target: $renameTarget)
            .confirmationDialog("keepOn.confirm.title \(item.title)", isPresented: $confirmKeptOff, titleVisibility: .visible) {
                Button("keepOn.confirm.action", role: .destructive) {
                    Task { await context.setOn(item, false, overridingKeepOn: true) }
                }
                Button("common.cancel", role: .cancel) {}
            } message: {
                Text("keepOn.confirm.message")
            }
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
            .sheet(isPresented: $showPage) {
                if case .lights(let group) = item {
                    BriturnLightPage(model: context.briturn, target: .group(group.id))
                }
            }
            .sheet(isPresented: $showLights) {
                if case .lights(let group) = item { GroupLightsSheet(context: context, groupID: group.id, layout: layout) }
            }
            .sheet(isPresented: $showGroupEditor) {
                // Offered only with `canGroupLights` and a non-empty group, which the editor's model needs.
                if case .lights(let group) = item, context.briturn.canGroupLights, !group.rows.isEmpty {
                    BriturnGroupEditorView(briturn: context.briturn, group: group, lightSymbol: layout.lightGroupIcon)
                }
            }
            .sheet(isPresented: $showControls) {
                if case .device(let row) = item, let model = context.deviceModel(row) {
                    NavigationStack { DeviceView(model: model) }
                }
            }
    }

    private var label: TileView {
        TileView(icon: layout.icon(for: item), title: item.title, state: stateText,
                 isOn: context.isLit(item, layout: layout), busy: context.isBusy(item) || isUpdating, layout: layout,
                 tint: context.iconColour(item, layout: layout), battery: batteryLevel, offline: isOffline,
                 keptOn: context.isKeptOn(item) && context.canKeepOn(item), problem: hasLightProblem)
    }

    /// A light group with a light that cannot be reached: its state words are red (the tile itself
    /// stays white or glass by whether anything is on).
    private var hasLightProblem: Bool {
        if case .lights(let group) = item { return group.tileProblem != nil }
        return false
    }

    /// A tap that turns `item` off asks first when it is Keep on; turning on never asks.
    private func tapSwitch(to value: Bool) {
        if !value, context.isKeptOn(item) { confirmKeptOff = true; return }
        Task { await context.setOn(item, value) }
    }

    /// Unreachable, where the state text reads "Offline" (`HomeContext.isOffline`).
    private var isOffline: Bool { context.isOffline(item) }

    /// A device's last battery reading, kept while it reads offline (battery devices sleep).
    private var batteryLevel: Double? {
        guard case .device(let row) = item else { return nil }
        return context.deviceModel(row)?.batteryLevel
    }

    /// A light group still showing its launch-cache readings.
    private var isUpdating: Bool {
        if case .lights(let group) = item { return group.isStale }
        return false
    }

    @ViewBuilder private var content: some View {
        if turnsOff {
            Button { tapSwitch(to: false) } label: { label }
                .buttonStyle(.plain)
                .disabled(context.isBusy(item))
        } else {
            tapContent
        }
    }

    @ViewBuilder private var tapContent: some View {
        switch item {
        case .device(let row):
            if let model = context.deviceModel(row), model.powerControl == nil {
                NavigationLink { DeviceView(model: model) } label: { label }.buttonStyle(.plain)
            } else {
                toggleButton
            }
        case .lights:
            Button { showPage = true } label: { label }.buttonStyle(.plain)
        case .speaker:
            toggleButton
        case .cast:
            Button { showCast = true } label: { label }.buttonStyle(.plain)
        }
    }

    private var toggleButton: some View {
        Button {
            tapSwitch(to: !(context.isOn(item) ?? false))
        } label: { label }
        .buttonStyle(.plain)
        .disabled(!context.canToggle(item) || context.isBusy(item))
    }

    /// "Closed", "Open" or "40% open" for a curtain with a reading; nil without one.
    private var positionText: String? {
        guard let open = context.openPercent(item, layout: layout), let isOpen = context.isOpen(item, layout: layout) else { return nil }
        let percent = Int(open.rounded())
        if !isOpen { return String(localized: "tile.position.closed") }
        return percent >= 100 ? String(localized: "tile.position.open") : String(localized: "tile.position.percentOpen \(percent)")
    }

    private var stateText: String {
        switch item {
        case .device(let row):
            if !context.isReachable(row) { return String(localized: "tile.offline") }
            guard let model = context.deviceModel(row), model.powerControl != nil else {
                return positionText ?? String(localized: "tile.controls")
            }
            guard let on = model.isOn else { return String(localized: "tile.unknown") }
            return on ? String(localized: "tile.on") : String(localized: "tile.off")
        case .lights(let group):
            // One short status, by priority: a light that cannot be reached ("Offline", "1 of 2 offline"),
            // else "Checking…" until a light reports, "Off", "1 of 2 on" while some are off, and a lit
            // light or group by its colour ("Warm white", "Ocean"). The full count is on the light's page.
            if let problem = group.tileProblem { return problem }
            guard group.knownCount > 0, let on = context.isOn(item) else { return String(localized: "tile.unknown") }
            if !on { return String(localized: "tile.off") }
            if group.rows.count > 1, group.onCount < group.rows.count { return HomeText.onOf(group.onCount, group.rows.count) }
            return context.lightColourName(item) ?? String(localized: "tile.on")
        case .speaker(let record):
            guard let on = context.speakers.isOn(record.id) else {
                return context.speakers.hasFailed(record.id) ? String(localized: "tile.offline") : String(localized: "tile.unknown")
            }
            return on ? String(localized: "tile.on") : String(localized: "speaker.standby")
        case .cast(let record):
            guard context.casts.isReachable(record.id) else {
                return context.casts.hasFailed(record.id) ? String(localized: "tile.offline") : String(localized: "tile.unknown")
            }
            return context.casts.state(record.id)?.appName ?? String(localized: "cast.ready")
        }
    }

    @ViewBuilder private var menu: some View {
        let starred = context.favorites.contains(item.key)
        Button { context.favorites.toggle(item.key) } label: {
            if starred {
                Label("menu.unfavorite", systemImage: "star.slash")
            } else {
                Label("menu.favorite", systemImage: "star")
            }
        }
        if context.canKeepOn(item) {
            let kept = context.isKeptOn(item)
            Button { context.keepOn.toggle(item.key) } label: {
                Label("menu.keepOn", systemImage: kept ? "checkmark" : GlowTheme.metrics.tile.keepOnSymbol)
            }
        }
        if case .device(let row) = item, context.deviceModel(row) != nil {
            Button { showControls = true } label: { Label("menu.controls", systemImage: "slider.horizontal.3") }
        }
        if case .device(let row) = item, context.tuya?.canRemoveDevices == true {
            Button(role: .destructive) { removeTarget = row.id } label: { Label("menu.removeDevice", systemImage: "trash") }
        }
        if case .speaker(let record) = item {
            Button { showSpeaker = true } label: { Label("menu.controls", systemImage: "slider.horizontal.3") }
            Menu {
                Picker("menu.room", selection: speakerRoomBinding(record)) {
                    Text("menu.room.own").tag(String?.none)
                    ForEach(context.tuyaRoomNames, id: \.self) { name in
                        Text(name).tag(String?.some(name))
                    }
                }
            } label: { Label("menu.room", systemImage: "square.grid.2x2") }
        }
        if case .cast(let record) = item {
            Button { showCast = true } label: { Label("menu.controls", systemImage: "slider.horizontal.3") }
            Menu {
                Picker("menu.room", selection: castRoomBinding(record)) {
                    Text("menu.room.own").tag(String?.none)
                    ForEach(context.tuyaRoomNames, id: \.self) { name in
                        Text(name).tag(String?.some(name))
                    }
                }
            } label: { Label("menu.room", systemImage: "square.grid.2x2") }
        }
        if case .lights(let group) = item {
            Button { showLights = true } label: { Label("menu.lights", systemImage: "list.bullet") }
            if context.briturn.canGroupLights {
                Button { showGroupEditor = true } label: { Label("menu.groupLights", systemImage: "square.stack.3d.up") }
            }
            if case .signedIn = context.briturn.phase {
                if group.rows.count == 1, let row = group.rows.first {
                    lightActions(row)
                    Button(role: .destructive) { resetTarget = row.id } label: { Label("menu.removeReset", systemImage: "trash") }
                } else {
                    // A grouped tile: each light gets its own actions.
                    ForEach(group.rows) { row in
                        Menu {
                            lightActions(row)
                            if row.device.groupID != nil {
                                Button { Task { _ = await context.briturn.removeFromGroup(id: row.id) } } label: {
                                    Label("menu.removeFromGroup", systemImage: "square.stack.3d.up.slash")
                                }
                            }
                            Button(role: .destructive) { resetTarget = row.id } label: {
                                Label("menu.removeReset", systemImage: "trash")
                            }
                        } label: { lightLabel(row, in: group) }
                    }
                }
            }
            Menu {
                Picker("menu.room", selection: roomBinding(group)) {
                    Text("rooms.section.unassigned").tag(String?.none)
                    ForEach(context.tuyaRoomNames, id: \.self) { name in
                        Text(name).tag(String?.some(name))
                    }
                }
            } label: { Label("menu.room", systemImage: "square.grid.2x2") }
        }
    }

    /// A light's name in a menu; two lights that share a name tell themselves apart by the short id
    /// suffix, as secondary text under the name.
    private func lightLabel(_ row: BriturnRow, in group: BriturnGroup) -> some View {
        Label {
            Text(row.displayName)
            if group.hasDuplicateName(row) { Text(row.idSuffix(length: context.briturn.idSuffixLength)) }
        } icon: {
            Image(systemName: "lightbulb")
        }
    }

    /// "Rename" and "Identify" for one light. Identify is off while the light cannot be reached or
    /// has no reading, and for a Keep-on tile (it switches the light off for a moment).
    @ViewBuilder private func lightActions(_ row: BriturnRow) -> some View {
        Button { renameTarget = row.id } label: { Label("device.rename", systemImage: "pencil") }
        Button { context.briturn.identify(id: row.id) } label: { Label("menu.light.identify", systemImage: "scope") }
            .disabled(context.isKeptOn(item) || !context.briturn.canIdentify(row))
    }

    private var removeConfirming: Binding<Bool> {
        Binding(get: { removeTarget != nil }, set: { if !$0 { removeTarget = nil } })
    }

    private func remove(wipe: Bool) {
        if let id = removeTarget, let home = context.tuya {
            Task { _ = await home.removeDevice(id: id, wipe: wipe) }
        }
        removeTarget = nil
    }

    private var resetConfirming: Binding<Bool> {
        Binding(get: { resetTarget != nil }, set: { if !$0 { resetTarget = nil } })
    }

    private func speakerRoomBinding(_ record: KEFSpeakerRecord) -> Binding<String?> {
        Binding(get: { context.speakers.record(record.id).flatMap { $0.room.isEmpty ? nil : $0.room } },
                set: { context.setRoom(of: record, to: $0) })
    }

    private func castRoomBinding(_ record: CastSpeakerRecord) -> Binding<String?> {
        Binding(get: { context.casts.record(record.id).flatMap { $0.room.isEmpty ? nil : $0.room } },
                set: { context.setRoom(of: record, to: $0) })
    }

    private func roomBinding(_ group: BriturnGroup) -> Binding<String?> {
        // A stored room that no longer exists reads as none: the picker only offers rooms that exist.
        Binding(get: { context.assignments.room(for: group.id).flatMap { context.tuyaRoomNames.contains($0) ? $0 : nil } },
                set: { context.assignments.assign(groupID: group.id, room: $0) })
    }
}

/// The lights of one group with their own switches, opened from its menu. On the wallpaper like
/// Accounts: a glass row for the group's brightness and colour, then a row per light, white while
/// the light is on and glass while it is off (the tile rules).
struct GroupLightsSheet: View {
    @ObservedObject var context: HomeContext
    let groupID: String
    let layout: HomeLayout
    @Environment(\.dismiss) private var dismiss
    @State private var showGroupPage = false

    private var rooms: GlowTheme.Metrics.Rooms { GlowTheme.metrics.rooms }
    private var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: rooms.cardRadius) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlowTheme.metrics.screen.contentSpacing) {
                    if let group = context.briturn.groups.first(where: { $0.id == groupID }) {
                        if group.rows.count > 1 {
                            // The full status the tile's one short word leaves out ("0 of 2 on, 1 offline").
                            Text(group.summary)
                                .font(GlowTheme.font(rooms.contentsSize, .semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        BriturnOfflineNote(model: context.briturn, rows: group.offlineRows)
                        if group.supportsBrightness { groupRow }
                        ForEach(group.rows) { row in lightRow(row, group: group) }
                    }
                }
                .padding(.horizontal, GlowTheme.metrics.screen.sidePadding)
                .padding(.vertical, GlowTheme.metrics.screen.sectionSpacing)
            }
            .glowScreen()
            .navigationTitle(context.briturn.groups.first { $0.id == groupID }?.displayTitle ?? "")
            .navigationBarTitleDisplayMode(.inline)
            // The bar sits on the wallpaper: white in both appearances.
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("accounts.done") { dismiss() }
                }
            }
            .sheet(isPresented: $showGroupPage) {
                BriturnLightPage(model: context.briturn, target: .group(groupID))
            }
        }
    }

    /// "Group brightness and colour": a glass row with a chevron, like the rows on Accounts.
    private var groupRow: some View {
        Button { showGroupPage = true } label: {
            HStack {
                Label("briturn.control.group", systemImage: "slider.horizontal.3")
                    .font(GlowTheme.font(rooms.nameSize, .semibold))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(GlowTheme.font(rooms.contentsSize, .semibold))
            }
            .padding(rooms.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glowGlass(in: shape, interactive: true)
        }
        .buttonStyle(.plain)
    }

    /// One light: white with black words while on (drawn in light appearance so its switch and
    /// words suit the white), glass while off or unknown, dimmed while offline.
    @ViewBuilder private func lightRow(_ row: BriturnRow, group: BriturnGroup) -> some View {
        let lit = row.isOn == true && row.device.online
        let content = BriturnRowView(model: context.briturn, row: row, group: group,
                                     symbol: layout.lightGroupIcon,
                                     tint: lit ? context.iconColour(.lights(group), layout: layout) : nil,
                                     identifyAllowed: !context.isKeptOn(.lights(group)))
            .padding(rooms.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        if lit {
            content
                .environment(\.colorScheme, .light)
                .background {
                    shape.fill(Color.glow(.paper).opacity(tile.onFillOpacity))
                        .shadow(color: Color.glow(.ink).opacity(tile.onShadowOpacity),
                                radius: GlowTheme.radius(forBlur: tile.onShadowBlur), x: 0, y: tile.onShadowOffsetY)
                }
        } else {
            content
                .glowGlass(in: shape)
                .opacity(row.device.online ? 1 : GlowTheme.metrics.glass.dimmedOpacity)
        }
    }
}
