import SwiftUI

/// A grid of `columns` equal columns whose cells in a row all take the height of the row's tallest
/// cell (a cell fills it with `.frame(maxHeight: .infinity)`, which tiles, scene tiles and room cards
/// do). A last row with fewer cells keeps the column width. With `adaptive` columns (the iPad's
/// as-many-as-fit grids) it is a plain lazy grid instead.
struct EqualHeightGrid<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    let columns: Int
    let spacing: Double
    var adaptive: [GridItem]?
    @ViewBuilder let cell: (Item) -> Cell
    @Environment(\.dynamicTypeSize) private var typeSize

    /// One column from the plist's `singleColumnFrom` Text Size up; the words need the width.
    private var effectiveColumns: Int { typeSize >= GlowTheme.singleColumnFrom ? 1 : max(1, columns) }

    private var rows: [[Item]] {
        let width = effectiveColumns
        return stride(from: 0, to: items.count, by: width).map { Array(items[$0..<min($0 + width, items.count)]) }
    }

    var body: some View {
        grid.dynamicTypeSize(...GlowTheme.gridCap)
    }

    @ViewBuilder private var grid: some View {
        if let adaptive {
            LazyVGrid(columns: typeSize >= GlowTheme.singleColumnFrom ? [GridItem(.flexible(), spacing: spacing)] : adaptive,
                      spacing: spacing) {
                ForEach(items) { cell($0) }
            }
        } else {
            Grid(horizontalSpacing: spacing, verticalSpacing: spacing) {
                ForEach(rows.indices, id: \.self) { index in
                    GridRow {
                        ForEach(rows[index]) { item in
                            cell(item).frame(maxHeight: .infinity)
                        }
                        ForEach(0..<max(0, effectiveColumns - rows[index].count), id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity).gridCellUnsizedAxes(.vertical)
                        }
                    }
                }
            }
        }
    }
}

extension EqualHeightGrid {
    /// The tile grid of the Glow screens: `tile.columns` equal-height columns on the iPhone, the
    /// layout's adaptive columns on the iPad.
    init(items: [Item], layout: HomeLayout, sizeClass: UserInterfaceSizeClass?, @ViewBuilder cell: @escaping (Item) -> Cell) {
        let tile = GlowTheme.metrics.tile
        self.init(items: items, columns: tile.columns, spacing: tile.spacing,
                  adaptive: sizeClass == .regular ? layout.tileColumns(sizeClass) : nil, cell: cell)
    }
}
