import SwiftUI

/// Home tab: summary line, the "On now" strip (tap to turn off) and the
/// favorites grid. The Accounts button stays here.
struct HomeView: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    let onAccounts: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: layout.gridSpacing) {
                    Text(HomeText.devicesOn(context.onCount)).font(.title3.weight(.semibold))
                    if !context.onNowItems.isEmpty { onNow }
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
            .refreshable { await context.refresh() }
        }
    }

    private var onNow: some View {
        VStack(alignment: .leading) {
            Text("home.onNow").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: layout.gridSpacing) {
                    ForEach(context.onNowItems) { item in
                        Button { Task { await context.setOn(item, false) } } label: {
                            TileView(icon: layout.icon(for: item), title: item.title,
                                     state: String(localized: "home.tapToTurnOff"), isOn: true,
                                     busy: context.isBusy(item), layout: layout)
                                .frame(width: layout.onNowChipWidth)
                        }
                        .buttonStyle(.plain)
                        .disabled(context.isBusy(item))
                    }
                }
            }
        }
    }

    private var favorites: some View {
        VStack(alignment: .leading) {
            Text("home.favorites").font(.headline)
            if context.favoriteItems.isEmpty {
                Text("home.favorites.empty").font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: gridColumns(layout.tileGridColumns, layout), spacing: layout.gridSpacing) {
                    ForEach(context.favoriteItems) { item in
                        ItemTile(context: context, item: item, layout: layout)
                    }
                }
            }
        }
    }
}
