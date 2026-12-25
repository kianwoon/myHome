import SwiftUI

/// "On now" (docs/ios27-option-a/HomeOptionA.dc.html, iPadHomeOptionA.dc.html): the title with a
/// glass "Turn All Off" capsule (it asks first), then the rooms as labels, each over a grid of the
/// tiles that are on. A tap on a tile turns that item off. With nothing on it says so. The iPhone
/// and the iPad Home share it; they differ in the number of columns and the title's size.
struct OnNowSection: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    let columns: Int
    let titleSize: Double
    @State private var confirmAllOff = false

    private var phone: GlowTheme.Metrics.Phone { GlowTheme.metrics.phone }
    private var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }

    /// What is on under one room's name; the room is nil for items no room holds.
    private struct Group: Identifiable {
        let id: String
        let room: String?
        let items: [HomeItem]
    }

    var body: some View {
        let items = context.onNowItems
        VStack(alignment: .leading, spacing: phone.contentSpacing) {
            HStack {
                Text("home.onNow")
                    .font(GlowTheme.font(titleSize, .bold))
                    .wallpaperText()
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                // Keep-on items are never switched here, so with only those on there is nothing to turn off.
                let switchable = context.offSelection(items).toSwitch
                if !switchable.isEmpty { allOffButton(disabled: switchable.allSatisfy { context.isBusy($0) }) }
            }
            LitBrightnessBar(context: context, roomID: nil, layout: layout)
            if items.isEmpty {
                Text("home.summary.allOff")
                    .font(GlowTheme.font(tile.nameSize, .semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: tile.minHeight)
                    .glowGlass(in: RoundedRectangle(cornerRadius: tile.radius))
            } else {
                GlassEffectContainer {
                    VStack(alignment: .leading, spacing: phone.contentSpacing) {
                        ForEach(groups(of: items)) { group in
                            Text(group.room ?? String(localized: "rooms.other"))
                                .font(GlowTheme.font(phone.roomLabelSize, .semibold))
                                .wallpaperText()
                                .padding(.top, phone.roomLabelTopPadding)
                                .padding(.leading, phone.roomLabelLeadingPadding)
                                .accessibilityAddTraits(.isHeader)
                            EqualHeightGrid(items: group.items, columns: columns, spacing: tile.spacing) { item in
                                ItemTile(context: context, item: item, layout: layout, turnsOff: true)
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog("home.allOff.confirm", isPresented: $confirmAllOff, titleVisibility: .visible) {
            Button("home.allOff", role: .destructive) {
                // Chosen when confirmed, from the items on now; Keep-on ones are left out.
                let items = context.offSelection(context.onNowItems).toSwitch
                Task { for item in items { await context.setOn(item, false) } }
            }
        } message: {
            if let staying = context.stayingOnText(items) { Text(staying) }
        }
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

    /// The "Turn all off" glass capsule; it asks first.
    private func allOffButton(disabled: Bool) -> some View {
        let pill = GlowTheme.metrics.allOff
        return Button { confirmAllOff = true } label: {
            HStack(spacing: pill.spacing) {
                if let icon = layout.offIcon {
                    Image(systemName: icon).font(GlowTheme.font(pill.glyphSize, .heavy))
                }
                Text("home.allOff").font(GlowTheme.font(pill.textSize, .semibold))
            }
            .foregroundStyle(.primary)
            .opacity(disabled ? pill.disabledOpacity : 1)
            .padding(.horizontal, pill.horizontalPadding)
            .glowMinHeight(pill.height)
            .glowGlass(in: Capsule(), interactive: !disabled)
        }
        .buttonStyle(GlassLabelButtonStyle())
        .disabled(disabled)
    }
}
