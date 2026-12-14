import SwiftUI

/// Home's "On now" section on the iPhone (docs/glow-mockup/Main.dc.html): the title with the "Turn
/// all off" pill, and one card listing everything that is on, grouped by room, or a dashed
/// "Everything is off" box when nothing is on.
struct OnNowSection: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    @State private var confirmAllOff = false

    private var screen: GlowTheme.Metrics.Screen { GlowTheme.metrics.screen }
    private var pill: GlowTheme.Metrics.AllOff { GlowTheme.metrics.allOff }
    private var empty: GlowTheme.Metrics.Empty { GlowTheme.metrics.empty }
    private var list: GlowTheme.Metrics.OnNowList { GlowTheme.metrics.onNowList }

    /// What is on under one room's name; the room is nil for items no room holds.
    private struct Group: Identifiable {
        let id: String
        let room: String?
        let items: [HomeItem]
    }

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
                card(groups(of: items))
                    .padding(.horizontal, screen.sidePadding)
            }
        }
        .confirmationDialog("home.allOff.confirm", isPresented: $confirmAllOff, titleVisibility: .visible) {
            Button("home.allOff", role: .destructive) {
                let items = context.onNowItems
                Task { for item in items { await context.setOn(item, false) } }
            }
        }
    }

    private func card(_ groups: [Group]) -> some View {
        let shape = RoundedRectangle(cornerRadius: list.radius)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(groups) { group in
                Text(header(group))
                    .textCase(.uppercase)
                    .font(GlowTheme.font(list.groupSize, .heavy))
                    .tracking(list.groupSize * list.groupTracking)
                    .foregroundStyle(Color.glow(.textMuted))
                    .padding(.top, list.groupTopPadding)
                    .padding(.bottom, list.groupBottomPadding)
                    .accessibilityAddTraits(.isHeader)
                ForEach(group.items) { item in
                    OnNowRow(context: context, item: item, layout: layout, metrics: list.row)
                }
            }
        }
        .padding(.horizontal, list.horizontalPadding)
        .padding(.top, list.topPadding)
        .padding(.bottom, list.bottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.glow(.surface), in: shape)
        .overlay(shape.strokeBorder(Color.glow(.border), lineWidth: list.borderWidth))
    }

    /// "Living room · 2": the room's name and how many of its items are on.
    private func header(_ group: Group) -> LocalizedStringKey {
        "home.onNow.group \(group.room ?? String(localized: "rooms.other")) \(group.items.count)"
    }

    /// The items that are on, under the first room that holds each, in the rooms' order; whatever no
    /// room holds goes last.
    private func groups(of items: [HomeItem]) -> [Group] {
        var rest = items
        var result = [Group]()
        for room in context.rooms {
            let keys = Set(room.items.map(\.key))
            let mine = rest.filter { keys.contains($0.key) }
            guard !mine.isEmpty else { continue }
            rest.removeAll { keys.contains($0.key) }
            result.append(Group(id: room.id, room: room.displayName, items: mine))
        }
        if !rest.isEmpty { result.append(Group(id: "", room: nil, items: rest)) }
        return result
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
}
