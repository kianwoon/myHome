import BriturnCloud
import SwiftUI

/// One light of a group with its own switch, as the control card lists it, by the tile rules: glass
/// with the light stripe while the light is on, plain glass while it is off or unknown, dimmed while
/// it cannot be reached.
struct GroupLightRow: View {
    @ObservedObject var context: HomeContext
    let row: BriturnRow
    let group: BriturnGroup
    let layout: HomeLayout

    @Environment(\.colorScheme) private var colorScheme

    private var rooms: GlowTheme.Metrics.Rooms { GlowTheme.metrics.rooms }
    private var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: rooms.cardRadius) }

    var body: some View {
        let lit = row.isOn == true && row.device.online
        let colour = lit ? context.statusColour(.lights(group), layout: layout, scheme: colorScheme) : nil
        BriturnRowView(model: context.briturn, row: row, group: group,
                       symbol: layout.lightGroupIcon, tint: colour,
                       identifyAllowed: !context.isKeptOn(.lights(group)))
            .padding(rooms.cardPadding)
            // Room for the stripe on every row, so the words never move when the light switches.
            .padding(.leading, tile.stripeGap)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glowGlass(in: shape)
            .lightStripe(colour)
            .opacity(row.device.online ? 1 : GlowTheme.metrics.glass.dimmedOpacity)
            .stateMotion(value: lit)
    }
}
