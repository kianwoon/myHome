import SwiftUI

/// Home tab: summary line, the "On now" strip (tap to turn off) and the
/// favorites grid. The Accounts button stays here.
struct HomeView: View {
    @ObservedObject var context: HomeContext
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    let layout: HomeLayout
    let onAccounts: () -> Void
    @State private var confirmAllOff = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: layout.gridSpacing) {
                    Text(HomeText.devicesOn(context.onCount)).font(.title3.weight(.semibold))
                    if !context.onNowItems.isEmpty { onNow }
                    SceneStrip(scenes: scenes, runs: runs, layout: layout)
                    favorites
                    ErrorLines(context: context)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(layout.gridSpacing)
            }
            .navigationTitle("home.title")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onAccounts) {
                        Label("home.accounts", systemImage: "person.crop.circle")
                    }
                }
            }
            .refreshable { await context.refresh(userInitiated: true) }
        }
    }

    /// Everything that is on, one row each with its own switch, and one
    /// button (confirmed first) that turns them all off.
    private var onNow: some View {
        VStack(alignment: .leading, spacing: layout.gridSpacing / 2) {
            HStack {
                Text("home.onNow").font(.headline)
                Spacer()
                Button("home.allOff", role: .destructive) { confirmAllOff = true }
                    .buttonStyle(.bordered)
                    // Red is reserved for destructive actions and failures; the neutral app tint would hide it.
                    .tint(.red)
                    .disabled(context.onNowItems.allSatisfy { context.isBusy($0) })
            }
            VStack(spacing: 0) {
                ForEach(context.onNowItems) { item in
                    onRow(item)
                    if item.id != context.onNowItems.last?.id { Divider() }
                }
            }
            .padding(.horizontal, layout.gridSpacing)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: layout.cornerRadius))
        }
        .confirmationDialog("home.allOff.confirm", isPresented: $confirmAllOff, titleVisibility: .visible) {
            Button("home.allOff", role: .destructive) {
                let items = context.onNowItems
                Task { for item in items { await context.setOn(item, false) } }
            }
        }
    }

    private func onRow(_ item: HomeItem) -> some View {
        HStack {
            Image(systemName: layout.icon(for: item))
                .foregroundStyle(context.lightColour(item) ?? .primary)
                .frame(width: layout.gridSpacing * 2)
            VStack(alignment: .leading) {
                Text(item.title).lineLimit(1)
                if let detail = detail(item) {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if context.isBusy(item) { ProgressView() }
            Toggle(item.title, isOn: Binding(get: { context.isOn(item) == true },
                                             set: { value in Task { await context.setOn(item, value) } }))
                .labelsHidden()
                .disabled(context.isBusy(item))
        }
        .padding(.vertical, layout.gridSpacing / 2)
    }

    /// The room it is in, and for a light group how many of its lights are on.
    private func detail(_ item: HomeItem) -> String? {
        let room = context.rooms.first { $0.items.contains { $0.key == item.key } }?.displayName
        var parts = [String]()
        if let room = room, room != item.title { parts.append(room) }
        if case .lights(let group) = item { parts.append(group.summary) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var favorites: some View {
        VStack(alignment: .leading) {
            Text("home.favorites").font(.headline)
            if context.favoriteItems.isEmpty {
                Text("home.favorites.empty").font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: layout.tileColumns(sizeClass), spacing: layout.gridSpacing) {
                    ForEach(context.favoriteItems) { item in
                        ItemTile(context: context, item: item, layout: layout)
                    }
                }
            }
        }
    }
}
