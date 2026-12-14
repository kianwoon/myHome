import BriturnCloud
import SwiftUI

/// The Rooms tab's offer to put light groups in rooms: shown while any light group has no valid
/// assignment and there are rooms to put them in. The button opens `SortLightsSheet`.
struct SortLightsBanner: View {
    @ObservedObject var context: HomeContext
    @State private var showSheet = false

    private var m: GlowTheme.Metrics.Rooms { GlowTheme.metrics.rooms }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.cardRadius) }

    var body: some View {
        if context.canSortLights {
            HStack(spacing: m.cardPadding) {
                Text("rooms.sort.banner \(context.unassignedGroups.count)")
                    .font(GlowTheme.font(m.summarySize, .heavy))
                    .foregroundStyle(Color.glow(.text))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { showSheet = true } label: {
                    Text("rooms.sort.action")
                        .font(GlowTheme.font(m.summarySize, .bold))
                        .foregroundStyle(Color.glow(.onText))
                        .padding(.horizontal, m.cardPadding)
                        .padding(.vertical, m.dotSpacing)
                        .background(Color.glow(.onFill), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(m.cardPadding)
            .background(Color.glow(.surface), in: shape)
            .overlay(shape.strokeBorder(Color.glow(.border), lineWidth: m.borderWidth))
            .sheet(isPresented: $showSheet) { SortLightsSheet(context: context) }
        }
    }
}

/// Every unassigned light group with a room picker, preselected with a suggestion from the names
/// (`RoomSuggestion`). Nothing is assigned until Apply; Cancel discards. The choices are seeded
/// once, when the sheet opens, so a poll that republishes the context never resets them.
struct SortLightsSheet: View {
    @ObservedObject var context: HomeContext
    @Environment(\.dismiss) private var dismiss
    /// Group id to chosen room; a group with no entry stays out of a room.
    @State private var choices: [String: String]
    private let roomNames: [String]

    init(context: HomeContext) {
        self.context = context
        var seen = Set<String>()
        let names = context.tuyaRoomNames.filter { seen.insert($0).inserted }
        roomNames = names
        var seeded: [String: String] = [:]
        for group in context.unassignedGroups {
            if let room = RoomSuggestion.suggest(groupName: group.title, rooms: names) { seeded[group.id] = room }
        }
        _choices = State(initialValue: seeded)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(context.unassignedGroups) { group in row(group) }
                } footer: {
                    Text("rooms.sort.footer")
                }
            }
            .navigationTitle("rooms.sort.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("rooms.sort.apply") { apply() }
                }
            }
        }
    }

    private func row(_ group: BriturnGroup) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(verbatim: group.title)
                Text("rooms.contents.lights \(group.rows.count)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Picker("menu.room", selection: binding(group)) {
                Text("rooms.section.unassigned").tag(String?.none)
                ForEach(roomNames, id: \.self) { name in
                    Text(verbatim: name).tag(String?.some(name))
                }
            }
            .labelsHidden()
        }
    }

    private func binding(_ group: BriturnGroup) -> Binding<String?> {
        Binding(get: { choices[group.id] },
                set: { choices[group.id] = $0 })
    }

    /// Assigns each row whose choice is a room. A row left on "Not in a room" is not touched, so a
    /// room name stored earlier (kept on purpose, for when its room returns) is never erased here.
    private func apply() {
        for group in context.unassignedGroups {
            if let room = choices[group.id] { context.assignments.assign(groupID: group.id, room: room) }
        }
        dismiss()
    }
}

/// The "Unassigned lights" heading and the light groups no room claims, as ordinary light tiles.
/// Shows nothing when every group is in a room.
struct UnassignedLightsSection: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    let titleSize: Double
    let spacing: Double
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let items = context.unassignedLightItems
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: spacing) {
                Text("rooms.unassigned.title")
                    .font(GlowTheme.font(titleSize, .heavy))
                    .foregroundStyle(Color.glow(.text))
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: layout.glowTileColumns(sizeClass), spacing: GlowTheme.metrics.tile.spacing) {
                    ForEach(items) { item in
                        ItemTile(context: context, item: item, layout: layout)
                    }
                }
            }
        }
    }
}
