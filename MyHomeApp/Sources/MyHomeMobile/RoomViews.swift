import SwiftUI

/// Rooms tab, arranged like the desktop: Tuya rooms, then Briturn light
/// groups, then devices in no room, each under its own header. A card opens
/// the room; its switch drives the whole room.
struct RoomsTab: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: layout.gridSpacing) {
                    ForEach(HomeRoom.Section.allCases, id: \.self) { section in
                        let rooms = context.rooms.filter { $0.section == section }
                        if !rooms.isEmpty {
                            Text(Self.header(section)).font(.title3.weight(.semibold))
                            LazyVGrid(columns: gridColumns(layout.roomGridColumns, layout),
                                      spacing: layout.gridSpacing) {
                                ForEach(rooms) { room in
                                    RoomCard(context: context, room: room, layout: layout)
                                }
                            }
                        }
                    }
                }
                .padding(layout.gridSpacing)
                if context.rooms.isEmpty {
                    if context.tuya?.loading == true || context.briturn.loading {
                        ProgressView()
                    } else {
                        Text("rooms.none").foregroundStyle(.secondary)
                    }
                }
                ErrorLines(context: context)
            }
            .navigationTitle("tab.rooms")
            .navigationDestination(for: String.self) { id in
                RoomDetailView(context: context, roomID: id, layout: layout)
            }
            .refreshable { await context.refresh() }
        }
    }
}

extension RoomsTab {
    static func header(_ section: HomeRoom.Section) -> LocalizedStringKey {
        switch section {
        case .rooms: return "rooms.title"
        case .lights: return "rooms.section.lights"
        case .unassigned: return "rooms.section.unassigned"
        }
    }
}

/// One room card. The switch is a sibling of the NavigationLink, not inside
/// its label, so taps on it are not swallowed by the link.
struct RoomCard: View {
    @ObservedObject var context: HomeContext
    let room: HomeRoom
    let layout: HomeLayout

    var body: some View {
        ZStack(alignment: .topTrailing) {
            NavigationLink(value: room.id) { label }.buttonStyle(.plain)
            Toggle(room.displayName, isOn: binding)
                .labelsHidden()
                .padding(layout.gridSpacing)
                .disabled(!context.canSwitch(room) || context.isBusy(room))
        }
    }

    private var label: some View {
        let counts = context.counts(room.items)
        return VStack(alignment: .leading, spacing: layout.gridSpacing / 2) {
            Image(systemName: layout.icon(for: room)).font(.title2)
            Spacer(minLength: 0)
            Text(room.displayName).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
            Text(HomeText.onOf(counts.on, counts.total)).font(.caption).foregroundStyle(.secondary)
        }
        .padding(layout.gridSpacing)
        .frame(maxWidth: .infinity, minHeight: layout.tileMinHeight, alignment: .topLeading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: layout.cornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: layout.cornerRadius))
    }

    private var binding: Binding<Bool> {
        Binding(get: { context.isOn(room) },
                set: { value in Task { await context.setRoom(room, to: value) } })
    }
}

/// Room detail: the room's devices and light groups as tiles.
struct RoomDetailView: View {
    @ObservedObject var context: HomeContext
    let roomID: String
    let layout: HomeLayout

    var body: some View {
        ScrollView {
            if let room = context.room(id: roomID) {
                LazyVGrid(columns: gridColumns(layout.tileGridColumns, layout), spacing: layout.gridSpacing) {
                    ForEach(room.items) { item in
                        ItemTile(context: context, item: item, layout: layout)
                    }
                }
                .padding(layout.gridSpacing)
                .navigationTitle(room.displayName)
            } else {
                ContentUnavailableView("rooms.gone", systemImage: layout.roomIcon)
            }
            ErrorLines(context: context)
        }
        .refreshable { await context.refresh() }
    }
}

/// The Tuya and Briturn error codes, each shown only when set.
struct ErrorLines: View {
    @ObservedObject var context: HomeContext

    var body: some View {
        VStack {
            if let code = context.tuya?.errorCode { Text(code) }
            if let code = context.briturn.errorCode { Text(code) }
        }
        .font(.footnote)
        .foregroundStyle(.red)
    }
}
