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
    /// Battery level as a fraction of full; nil hides the battery reading.
    var battery: Double? = nil
    /// The colour a light that is on really shows; nil takes the neutral on look.
    var lightColour: Color? = nil
    /// True when the item cannot be reached: its state shows as a red badge.
    var offline: Bool = false

    /// Off dims to `.quaternary`; on is the light's colour, else the neutral `OnLook`.
    private var fill: AnyShapeStyle {
        guard isOn else { return AnyShapeStyle(.quaternary) }
        return AnyShapeStyle(lightColour ?? OnLook.fill)
    }

    private var foreground: AnyShapeStyle {
        guard isOn else { return AnyShapeStyle(.primary) }
        return AnyShapeStyle(lightColour.map(LightTint.foreground(on:)) ?? OnLook.foreground)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.gridSpacing / 2) {
            Image(systemName: icon).font(.title2)
            Spacer(minLength: 0)
            Text(title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
            HStack {
                if offline {
                    StatusBadge(tone: .red, symbol: layout.offlineIcon, layout: layout) { Text(state) }
                } else {
                    Text(state)
                }
                Spacer(minLength: 0)
                if let battery { batteryLabel(battery) }
            }
            .font(.caption)
        }
        .foregroundStyle(foreground)
        .padding(layout.gridSpacing)
        .frame(maxWidth: .infinity, minHeight: layout.tileMinHeight, alignment: .topLeading)
        .background(fill, in: RoundedRectangle(cornerRadius: layout.cornerRadius))
        .overlay(alignment: .topTrailing) {
            if busy { ProgressView().padding(layout.gridSpacing) }
        }
        .contentShape(RoundedRectangle(cornerRadius: layout.cornerRadius))
    }

    /// The level as a percent with the configured symbol; at or below `batteryLowPercent` it
    /// becomes an orange badge with the low symbol.
    @ViewBuilder private func batteryLabel(_ level: Double) -> some View {
        let low = layout.batteryLowPercent.map { level * 100 <= Double($0) } ?? false
        let symbol = low ? (layout.batteryLowIcon ?? layout.batteryIcon) : layout.batteryIcon
        let text = Text(level, format: .percent.precision(.fractionLength(0)))
        Group {
            if low {
                StatusBadge(tone: .orange, symbol: symbol, layout: layout) { text }
            } else {
                HStack(spacing: layout.gridSpacing / 4) {
                    if let symbol { Image(systemName: symbol) }
                    text
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("tile.battery \(text)"))
    }
}

/// A small capsule with an icon and words in a status colour (red = offline or failed,
/// orange = needs attention). Status colours appear only here, never as a tile fill.
struct StatusBadge<Label: View>: View {
    let tone: Color
    let symbol: String?
    let layout: HomeLayout
    @ViewBuilder let label: () -> Label

    var body: some View {
        HStack(spacing: layout.gridSpacing / 4) {
            if let symbol { Image(systemName: symbol) }
            label()
        }
        .fontWeight(.semibold)
        .foregroundStyle(LightTint.foreground(on: tone))
        .padding(.horizontal, layout.gridSpacing / 2)
        .padding(.vertical, layout.gridSpacing / 4)
        .background(tone, in: Capsule())
    }
}
