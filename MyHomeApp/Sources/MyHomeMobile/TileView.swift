import SwiftUI

/// Strings with counts, shared by cards, tiles and the summary line.
enum HomeText {
    static func onOf(_ on: Int, _ total: Int) -> String {
        String(localized: "rooms.summary \(on) \(total)")
    }

    static func devicesOn(_ count: Int) -> String {
        count == 0 ? String(localized: "home.summary.none") : String(localized: "home.summary.on \(count)")
    }
}

/// Columns for a grid: `count` flexible columns separated by the layout spacing. In regular
/// width (iPad) with a configured `minWidth`, as many columns as fit that width instead.
func gridColumns(_ count: Int, _ layout: HomeLayout, minWidth: Double?, regular: Bool) -> [GridItem] {
    if regular, let minWidth {
        return [GridItem(.adaptive(minimum: minWidth), spacing: layout.gridSpacing)]
    }
    return Array(repeating: GridItem(.flexible(), spacing: layout.gridSpacing), count: count)
}

extension HomeLayout {
    /// Columns of a device-tile grid at the given horizontal size class.
    func tileColumns(_ sizeClass: UserInterfaceSizeClass?) -> [GridItem] {
        gridColumns(tileGridColumns, self, minWidth: tileMinWidth, regular: sizeClass == .regular)
    }

    /// Columns of the room-card grid at the given horizontal size class.
    func roomColumns(_ sizeClass: UserInterfaceSizeClass?) -> [GridItem] {
        gridColumns(roomGridColumns, self, minWidth: roomCardMinWidth, regular: sizeClass == .regular)
    }
}

/// The look of one device / light-group tile: icon, name and state. It is
/// only a label; the caller wraps it in a Button or NavigationLink.
struct TileView: View {
    let icon: String
    let title: String
    let state: String
    let isOn: Bool
    let busy: Bool
    let layout: HomeLayout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.gridSpacing / 2) {
            Image(systemName: icon).font(.title2)
            Spacer(minLength: 0)
            Text(title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
            Text(state).font(.caption)
        }
        .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(layout.gridSpacing)
        .frame(maxWidth: .infinity, minHeight: layout.tileMinHeight, alignment: .topLeading)
        .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                    in: RoundedRectangle(cornerRadius: layout.cornerRadius))
        .overlay(alignment: .topTrailing) {
            if busy { ProgressView().padding(layout.gridSpacing) }
        }
        .contentShape(RoundedRectangle(cornerRadius: layout.cornerRadius))
    }
}
