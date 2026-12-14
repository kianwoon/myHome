import BriturnCloud
import SwiftUI

/// One light of a group with its own switch, as the control card lists it: white with black words
/// while the light is on (drawn in light appearance so its switch and words suit the white), glass
/// while it is off or unknown, dimmed while it cannot be reached (the tile rules).
struct GroupLightRow: View {
    @ObservedObject var context: HomeContext
    let row: BriturnRow
    let group: BriturnGroup
    let layout: HomeLayout

    private var rooms: GlowTheme.Metrics.Rooms { GlowTheme.metrics.rooms }
    private var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: rooms.cardRadius) }

    var body: some View {
        let lit = row.isOn == true && row.device.online
        let content = BriturnRowView(model: context.briturn, row: row, group: group,
                                     symbol: layout.lightGroupIcon,
                                     tint: lit ? context.iconColour(.lights(group), layout: layout) : nil,
                                     identifyAllowed: !context.isKeptOn(.lights(group)))
            .padding(rooms.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        if lit {
            content
                .environment(\.colorScheme, .light)
                .background {
                    shape.fill(Color.glow(.paper).opacity(tile.onFillOpacity))
                        .shadow(color: Color.glow(.ink).opacity(tile.onShadowOpacity),
                                radius: GlowTheme.radius(forBlur: tile.onShadowBlur), x: 0, y: tile.onShadowOffsetY)
                }
        } else {
            content
                .glowGlass(in: shape)
                .opacity(row.device.online ? 1 : GlowTheme.metrics.glass.dimmedOpacity)
        }
    }
}
