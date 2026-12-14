import SwiftUI

/// The iPhone's tab bar (Glow): a rounded bar floating above the content with an icon and a label
/// per section; the selected one sits in a light pill. It replaces the system tab bar, which the
/// `TabView` hides, so each tab keeps its own navigation stack and state.
struct FloatingTabBar: View {
    @Binding var selection: MainSection

    private var m: GlowTheme.Metrics.TabBar { GlowTheme.metrics.tabBar }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.radius) }

    /// Height the content must leave free at the bottom so nothing scrolls under the bar.
    static var clearance: Double {
        let metrics = GlowTheme.metrics
        return metrics.tabBar.height + metrics.tabBar.bottomMargin + metrics.screen.contentSpacing
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(MainSection.allCases) { item in
                itemButton(item)
            }
        }
        .padding(m.padding)
        .frame(height: m.height)
        .background {
            // The frosted blur under the bar's own tint, so content passing beneath shows through softly.
            shape.fill(.ultraThinMaterial)
            shape.fill(Color.glow(.barFill).opacity(m.fillOpacity))
        }
        .overlay(shape.strokeBorder(Color.glow(.paper).opacity(m.borderOpacity), lineWidth: m.borderWidth))
        .shadow(color: Color.glow(.ink).opacity(m.shadowOpacity), radius: GlowTheme.radius(forBlur: m.shadowBlur),
                x: 0, y: m.shadowOffsetY)
        .padding(.horizontal, m.sideMargin)
        .padding(.bottom, m.bottomMargin)
    }

    private func itemButton(_ item: MainSection) -> some View {
        let selected = selection == item
        return Button { selection = item } label: {
            VStack(spacing: m.itemSpacing) {
                Image(systemName: item.symbol).font(.system(size: m.iconSize, weight: selected ? .semibold : .regular))
                Text(item.title).font(GlowTheme.font(m.labelSize, selected ? .heavy : .bold))
            }
            .foregroundStyle(Color.glow(selected ? .paper : .textMuted))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(selected ? Color.glow(.paper).opacity(m.selectedOpacity) : .clear,
                        in: RoundedRectangle(cornerRadius: m.itemRadius))
            .contentShape(RoundedRectangle(cornerRadius: m.itemRadius))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
