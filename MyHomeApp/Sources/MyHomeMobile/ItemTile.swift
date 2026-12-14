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
    /// How the item looks: a tile, or (the iPad's room cards) one slim row. Every action is the same.
    var face: Face = .tile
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

    var body: some View {
        content
            .contextMenu { menu }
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
                if case .lights(let group) = item { GroupLightsSheet(context: context, groupID: group.id) }
            }
            .sheet(isPresented: $showGroupEditor) {
                // Offered only with `canGroupLights` and a non-empty group, which the editor's model needs.
                if case .lights(let group) = item, context.briturn.canGroupLights, !group.rows.isEmpty {
                    BriturnGroupEditorView(briturn: context.briturn, group: group)
                }
            }
            .sheet(isPresented: $showControls) {
                if case .device(let row) = item, let model = context.deviceModel(row) {
                    NavigationStack { DeviceView(model: model) }
                }
            }
    }

    enum Face { case tile, row }

    @ViewBuilder private var label: some View {
        switch face {
        case .tile: tile
        case .row:
            PadDeviceRow(title: item.title, state: stateText, isOn: context.isOn(item) == true,
                         busy: context.isBusy(item) || isUpdating, light: context.lightRGB(item))
        }
    }

    private var tile: TileView {
        TileView(icon: layout.icon(for: item), title: item.title, state: stateText,
                 isOn: context.isOn(item) == true, busy: context.isBusy(item) || isUpdating, layout: layout,
                 tint: context.iconColour(item, layout: layout), battery: batteryLevel, offline: isOffline)
    }

    /// Unreachable, where the state text reads "Offline": a device offline in the cloud and out
    /// of Bluetooth range, or a speaker that failed to answer. A light group's summary counts
    /// its offline lights itself.
    private var isOffline: Bool {
        switch item {
        case .device(let row): return !context.isReachable(row)
        case .lights: return false
        case .speaker(let record): return context.speakers.isOn(record.id) == nil && context.speakers.hasFailed(record.id)
        case .cast(let record): return !context.casts.isReachable(record.id) && context.casts.hasFailed(record.id)
        }
    }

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
            Button { Task { await context.setOn(item, false) } } label: { label }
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
            Task { await context.setOn(item, !(context.isOn(item) ?? false)) }
        } label: { label }
        .buttonStyle(.plain)
        .disabled(!context.canToggle(item) || context.isBusy(item))
    }

    private var stateText: String {
        switch item {
        case .device(let row):
            if !context.isReachable(row) { return String(localized: "tile.offline") }
            guard let model = context.deviceModel(row), model.powerControl != nil else {
                return String(localized: "tile.controls")
            }
            guard let on = model.isOn else { return String(localized: "tile.unknown") }
            return on ? String(localized: "tile.on") : String(localized: "tile.off")
        case .lights(let group):
            // A lit light is named by its colour ("Warm white", "Ocean"), a group adds how many are on.
            // One that is off simply reads "Off"; unknown or offline lights keep the group's summary.
            if context.isOn(item) == false, group.offlineCount == 0, group.knownCount > 0 { return String(localized: "tile.off") }
            guard let name = context.lightColourName(item) else { return group.summary }
            return group.rows.count > 1 ? String(localized: "tile.colourGroup \(name) \(group.summary)") : name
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
                    Button(role: .destructive) { resetTarget = row.id } label: { Label("menu.removeReset", systemImage: "trash") }
                } else {
                    // A grouped tile: each light gets its own actions.
                    ForEach(group.rows) { row in
                        Menu {
                            if row.device.groupID != nil {
                                Button { Task { _ = await context.briturn.removeFromGroup(id: row.id) } } label: {
                                    Label("menu.removeFromGroup", systemImage: "square.stack.3d.up.slash")
                                }
                            }
                            Button(role: .destructive) { resetTarget = row.id } label: {
                                Label("menu.removeReset", systemImage: "trash")
                            }
                        } label: { Label(row.device.name, systemImage: "lightbulb") }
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

/// The lights of one group with their own switches, opened from its menu.
struct GroupLightsSheet: View {
    @ObservedObject var context: HomeContext
    let groupID: String
    @Environment(\.dismiss) private var dismiss
    @State private var showGroupPage = false

    var body: some View {
        NavigationStack {
            List {
                if let group = context.briturn.groups.first(where: { $0.id == groupID }) {
                    if group.supportsBrightness {
                        Button { showGroupPage = true } label: {
                            Label("briturn.control.group", systemImage: "slider.horizontal.3")
                        }
                    }
                    ForEach(group.rows) { row in
                        BriturnRowView(model: context.briturn, row: row, group: group)
                    }
                }
            }
            .navigationTitle(context.briturn.groups.first { $0.id == groupID }?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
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
}
