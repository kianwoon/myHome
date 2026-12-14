import SwiftUI

/// One chip in Home's "On now" row (Glow): a round icon (the light's real colour with a glow for a
/// lit light, else the neutral on look), a small power button that turns the item off, its name
/// and the room / group line.
struct OnNowCard: View {
    @ObservedObject var context: HomeContext
    let item: HomeItem
    /// The room it is in, and for a light group how many of its lights are on.
    let detail: String?
    let layout: HomeLayout

    private var m: GlowTheme.Metrics.Chip { GlowTheme.metrics.chip }
    private var light: Color? { context.lightColour(item) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                well
                Spacer(minLength: 0)
                powerButton
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title)
                    .font(GlowTheme.font(m.nameSize, .bold))
                    .foregroundStyle(Color.glow(.text))
                    .lineLimit(1)
                Text(detail ?? "")
                    .font(GlowTheme.font(m.detailSize, .regular))
                    .foregroundStyle(Color.glow(.textMuted))
                    .lineLimit(1)
            }
        }
        .padding(m.padding)
        .frame(width: m.width, height: m.height, alignment: .topLeading)
        .background(Color.glow(.surface), in: RoundedRectangle(cornerRadius: m.radius))
        .overlay(RoundedRectangle(cornerRadius: m.radius).strokeBorder(Color.glow(.border), lineWidth: m.borderWidth))
    }

    private var well: some View {
        Image(systemName: layout.icon(for: item))
            .font(.system(size: m.glyphSize, weight: .semibold))
            .foregroundStyle(Color.glow(light == nil ? .onText : .litText))
            .frame(width: m.iconSize, height: m.iconSize)
            .background(light ?? Color.glow(.onFill), in: Circle())
            .shadow(color: (light ?? .clear).opacity(m.glowOpacity), radius: GlowTheme.radius(forBlur: m.glowBlur))
            .stateMotion(value: light)
            .accessibilityHidden(true)
    }

    private var powerButton: some View {
        Button { Task { await context.setOn(item, false) } } label: {
            ZStack {
                if context.isBusy(item) {
                    ProgressView()
                } else if let icon = layout.offIcon {
                    Image(systemName: icon).font(.system(size: m.offGlyphSize, weight: .heavy))
                } else {
                    Text("tile.off").font(GlowTheme.font(m.detailSize, .heavy))
                }
            }
            .foregroundStyle(Color.glow(.controlGlyph))
            .frame(width: m.offSize, height: m.offSize)
            .background(Color.glow(.control), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(context.isBusy(item))
        .accessibilityLabel(Text("home.onNow.turnOff \(item.title)"))
    }
}

/// Home's "On now" section: the title with the "Turn all off" pill, and the chips scrolling
/// sideways off the right edge, or a dashed "Everything is off" box when nothing is on.
struct OnNowSection: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    @State private var confirmAllOff = false

    private var screen: GlowTheme.Metrics.Screen { GlowTheme.metrics.screen }
    private var pill: GlowTheme.Metrics.AllOff { GlowTheme.metrics.allOff }
    private var empty: GlowTheme.Metrics.Empty { GlowTheme.metrics.empty }

    var body: some View {
        let items = context.onNowItems
        VStack(alignment: .leading, spacing: screen.contentSpacing) {
            HStack {
                Text("home.onNow")
                    .font(GlowTheme.font(screen.sectionTitleSize, .heavy))
                    .foregroundStyle(Color.glow(.text))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                allOffButton(disabled: items.allSatisfy { context.isBusy($0) })
            }
            .padding(.horizontal, screen.sidePadding)
            if items.isEmpty {
                Text("home.onNow.empty")
                    .font(GlowTheme.font(empty.textSize, .regular))
                    .foregroundStyle(Color.glow(.textMuted))
                    .frame(maxWidth: .infinity, minHeight: empty.height, maxHeight: empty.height)
                    .overlay(
                        RoundedRectangle(cornerRadius: empty.radius)
                            .strokeBorder(Color.glow(.dashed), style: StrokeStyle(lineWidth: empty.lineWidth, dash: empty.dash.map { CGFloat($0) })))
                    .padding(.horizontal, screen.sidePadding)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: GlowTheme.metrics.chip.spacing) {
                        ForEach(items) { item in
                            OnNowCard(context: context, item: item, detail: detail(item), layout: layout)
                        }
                    }
                }
                .contentMargins(.horizontal, screen.sidePadding, for: .scrollContent)
            }
        }
        .confirmationDialog("home.allOff.confirm", isPresented: $confirmAllOff, titleVisibility: .visible) {
            Button("home.allOff", role: .destructive) {
                let items = context.onNowItems
                Task { for item in items { await context.setOn(item, false) } }
            }
        }
    }

    /// The "Turn all off" pill; it asks first.
    private func allOffButton(disabled: Bool) -> some View {
        Button { confirmAllOff = true } label: {
            HStack(spacing: pill.spacing) {
                if let icon = layout.offIcon {
                    Image(systemName: icon).font(.system(size: pill.glyphSize, weight: .heavy))
                }
                Text("home.allOff").font(GlowTheme.font(pill.textSize, .bold))
            }
            .foregroundStyle(Color.glow(.dangerText))
            .padding(.horizontal, pill.horizontalPadding)
            .frame(height: pill.height)
            .background(Color.glow(.dangerFill), in: Capsule())
            .opacity(disabled ? pill.disabledOpacity : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    /// The room it is in, and for a light group how many of its lights are on.
    private func detail(_ item: HomeItem) -> String? {
        let room = context.rooms.first { $0.items.contains { $0.key == item.key } }?.displayName
        var parts = [String]()
        if let room = room, room != item.title { parts.append(room) }
        if case .lights(let group) = item, group.rows.count > 1 { parts.append(group.summary) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
