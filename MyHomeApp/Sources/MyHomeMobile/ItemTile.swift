import SwiftUI

/// A tile for one device or light group. Tap toggles a switchable item (a
/// device with a power control, see `PrimaryPowerRule`); a device without one
/// opens its DeviceView, and a light group opens its BriturnLightPage. Long-press opens a menu: favorite, a device's full
/// controls, and for a light group the light list and Room.
struct ItemTile: View {
    @ObservedObject var context: HomeContext
    let item: HomeItem
    let layout: HomeLayout
    @State private var showLights = false
    @State private var showControls = false
    @State private var showPage = false

    var body: some View {
        content
            .contextMenu { menu }
            .sheet(isPresented: $showPage) {
                if case .lights(let group) = item {
                    BriturnLightPage(model: context.briturn, target: .group(group.id))
                }
            }
            .sheet(isPresented: $showLights) {
                if case .lights(let group) = item { GroupLightsSheet(context: context, groupID: group.id) }
            }
            .sheet(isPresented: $showControls) {
                if case .device(let row) = item, let model = context.deviceModel(row) {
                    NavigationStack { DeviceView(model: model) }
                }
            }
    }

    private var tile: TileView {
        TileView(icon: layout.icon(for: item), title: item.title, state: stateText,
                 isOn: context.isOn(item) == true, busy: context.isBusy(item), layout: layout)
    }

    @ViewBuilder private var content: some View {
        switch item {
        case .device(let row):
            if let model = context.deviceModel(row), model.powerControl == nil {
                NavigationLink { DeviceView(model: model) } label: { tile }.buttonStyle(.plain)
            } else {
                toggleButton
            }
        case .lights:
            Button { showPage = true } label: { tile }.buttonStyle(.plain)
        }
    }

    private var toggleButton: some View {
        Button {
            Task { await context.setOn(item, !(context.isOn(item) ?? false)) }
        } label: { tile }
        .buttonStyle(.plain)
        .disabled(context.isOn(item) == nil || context.isBusy(item))
    }

    private var stateText: String {
        switch item {
        case .device(let row):
            if row.online == false { return String(localized: "tile.offline") }
            guard let model = context.deviceModel(row), model.powerControl != nil else {
                return String(localized: "tile.controls")
            }
            guard let on = model.isOn else { return String(localized: "tile.unknown") }
            return on ? String(localized: "tile.on") : String(localized: "tile.off")
        case .lights(let group):
            return HomeText.onOf(group.onCount, group.rows.count)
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
        if case .lights(let group) = item {
            Button { showLights = true } label: { Label("menu.lights", systemImage: "list.bullet") }
            Menu {
                Picker("menu.room", selection: roomBinding(group)) {
                    Text("menu.room.own").tag(String?.none)
                    ForEach(context.tuyaRoomNames, id: \.self) { name in
                        Text(name).tag(String?.some(name))
                    }
                }
            } label: { Label("menu.room", systemImage: "square.grid.2x2") }
        }
    }

    private func roomBinding(_ group: BriturnGroup) -> Binding<String?> {
        Binding(get: { context.assignments.room(for: group.id) },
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
