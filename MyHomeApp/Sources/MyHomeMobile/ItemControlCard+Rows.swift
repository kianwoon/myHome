import BriturnCloud
import CastControl
import KEFControl
import SwiftUI

/// The card's lower half: the lights of a group, and every action the tile's old long-press menu
/// offered, as glass rows with the same guards.
extension ItemControlCard {
    // MARK: - Lights of a group ("Show lights")

    @ViewBuilder var lightsSection: some View {
        if case .lights(let group) = current {
            Section {
                if group.rows.count > 1 {
                    // The full status the tile's one short word leaves out ("0 of 2 on, 1 offline").
                    Text(group.summary)
                        .font(GlowTheme.font(GlowTheme.metrics.rooms.contentsSize, .semibold))
                        .listRowBackground(Color.clear)
                }
                BriturnOfflineNote(model: context.briturn, rows: group.offlineRows)
                    .listRowBackground(Color.clear)
                ForEach(group.rows) { row in
                    GroupLightRow(context: context, row: row, group: group, layout: layout)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } header: {
                Text("menu.lights").wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
            }
        }
    }

    // MARK: - Actions

    @ViewBuilder var actionsSection: some View {
        GlowSection {
            let starred = context.favorites.contains(current.key)
            Button { context.favorites.toggle(current.key) } label: {
                if starred {
                    Label("menu.unfavorite", systemImage: "star.slash")
                } else {
                    Label("menu.favorite", systemImage: "star")
                }
            }
            if context.canKeepOn(current) {
                let kept = context.isKeptOn(current)
                Button { context.keepOn.toggle(current.key) } label: {
                    Label("menu.keepOn", systemImage: kept ? "checkmark" : tile.keepOnSymbol)
                }
            }
            switch current {
            case .device(let row):
                if let model = context.deviceModel(row) {
                    NavigationLink {
                        DeviceView(model: model, onHideFromHome: context.canHideFromHome(row)
                                   ? { context.hiddenFromHome.hide(row.id); dismiss() } : nil)
                    } label: {
                        Label("menu.controls", systemImage: "slider.horizontal.3")
                    }
                }
                if context.tuya?.canRemoveDevices == true {
                    Button(role: .destructive) { removeTarget = row.id } label: { Label("menu.removeDevice", systemImage: "trash") }
                }
            case .speaker(let record):
                roomPicker(selection: speakerRoomBinding(record), none: "menu.room.own")
            case .cast(let record):
                roomPicker(selection: castRoomBinding(record), none: "menu.room.own")
            case .lights(let group):
                if context.briturn.canGroupLights {
                    Button { showGroupEditor = true } label: { Label("menu.groupLights", systemImage: "square.stack.3d.up") }
                }
                roomPicker(selection: roomBinding(group), none: "rooms.section.unassigned")
            }
        }
    }

    private func roomPicker(selection: Binding<String?>, none: LocalizedStringKey) -> some View {
        Picker(selection: selection) {
            Text(none).tag(String?.none)
            ForEach(context.tuyaRoomNames, id: \.self) { name in
                Text(name).tag(String?.some(name))
            }
        } label: { Label("menu.room", systemImage: "square.grid.2x2") }
        .pickerStyle(.menu)
    }

    /// Rename, Identify and Remove & reset for the lights of a group: a single light's directly, a
    /// grouped tile's in a menu per light (with Remove from group for a light that is in one).
    @ViewBuilder var lightActionsSection: some View {
        if case .lights(let group) = current, case .signedIn = context.briturn.phase {
            GlowSection {
                if group.rows.count == 1, let row = group.rows.first {
                    lightActions(row)
                    Button(role: .destructive) { resetTarget = row.id } label: { Label("menu.removeReset", systemImage: "trash") }
                } else {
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
            .disabled(context.isKeptOn(current) || !context.briturn.canIdentify(row))
    }

    // MARK: - Room bindings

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
