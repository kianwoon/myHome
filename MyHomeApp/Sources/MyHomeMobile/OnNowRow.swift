import SwiftUI

/// One line of an "On now" list, on the iPhone card and the iPad panel: the item's icon (a lit
/// light in its real colour, with a glow), its name, an optional second line, and a switch that is
/// on (the item is listed because it is on); flipping it turns the item off.
struct OnNowRow: View {
    @ObservedObject var context: HomeContext
    let item: HomeItem
    let layout: HomeLayout
    let metrics: GlowTheme.Metrics.OnNowRow
    /// The second line (the iPad's room and colour); nil on the iPhone, where the group header says the room.
    var detail: String?

    private var m: GlowTheme.Metrics.OnNowRow { metrics }
    private var light: Color? { context.lightColour(item) }
    /// The type colour (a lit lamp's own) made legible on the near-white circle; also the switch's track.
    private var tint: Color { context.iconColour(item, layout: layout) }
    private var paper: Color { Color.glow(.paper) }

    var body: some View {
        HStack(spacing: m.rowSpacing) {
            Image(systemName: layout.icon(for: item))
                .font(.system(size: m.glyph, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: m.icon, height: m.icon)
                .background(paper.opacity(GlowTheme.metrics.tile.onFillOpacity), in: Circle())
                .shadow(color: (light ?? .clear).opacity(m.glowOpacity), radius: GlowTheme.radius(forBlur: m.glowBlur))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title)
                    .font(GlowTheme.font(m.nameSize, .bold))
                    .foregroundStyle(paper)
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(GlowTheme.font(m.detailSize, .regular))
                        .foregroundStyle(paper.opacity(GlowTheme.metrics.glass.subtextOpacity))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            offSwitch
        }
        .frame(height: m.rowHeight)
        .stateMotion(value: light)
    }

    private var offSwitch: some View {
        Button { Task { await context.setOn(item, false) } } label: {
            Capsule()
                .fill(tint)
                .frame(width: m.switchWidth, height: m.switchHeight)
                .overlay(alignment: .trailing) {
                    Circle()
                        .fill(paper)
                        .frame(width: m.knob, height: m.knob)
                        .overlay { if context.isBusy(item) { ProgressView().controlSize(.mini).tint(tint) } }
                        .padding(.trailing, m.knobInset)
                }
        }
        .buttonStyle(.plain)
        .disabled(context.isBusy(item))
        .accessibilityLabel(Text("home.onNow.turnOff \(item.title)"))
    }
}
