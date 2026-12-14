import BriturnCloud
import SwiftUI

/// One collapsible Briturn group: header with summary and group power, then
/// its lights. Collapsed unless `expanded` holds the group's id.
struct BriturnGroupView: View {
    @ObservedObject var model: BriturnModel
    let group: BriturnGroup
    @Binding var expanded: Set<String>
    @State private var showPage = false

    var body: some View {
        DisclosureGroup(isExpanded: isExpanded) {
            if group.supportsBrightness {
                Button { showPage = true } label: {
                    Label("briturn.control.group", systemImage: "slider.horizontal.3")
                }
            }
            ForEach(group.rows) { row in
                BriturnRowView(model: model, row: row, group: group)
            }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(group.title)
                    Text(group.summary).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if group.isStale { BriturnUpdatingMark() }
                if let on = group.powerState {
                    Toggle(group.title, isOn: binding(on))
                        .labelsHidden()
                        .disabled(model.busyID != nil || group.controllable.isEmpty)
                } else {
                    BriturnUnknownPower(loading: model.loading)
                }
            }
        }
        .sheet(isPresented: $showPage) { BriturnLightPage(model: model, target: .group(group.id)) }
    }

    private var isExpanded: Binding<Bool> {
        Binding(get: { expanded.contains(group.id) },
                set: { open in
                    if open { expanded.insert(group.id) } else { expanded.remove(group.id) }
                })
    }

    private func binding(_ on: Bool) -> Binding<Bool> {
        Binding(get: { on },
                set: { value in Task { await model.set(group, to: value) } })
    }
}

/// Stands in for a power switch while the power is unknown: never a switch in the off position.
struct BriturnUnknownPower: View {
    /// A read is in flight: show progress instead of the dash.
    let loading: Bool

    var body: some View {
        Group {
            if loading {
                ProgressView().controlSize(.small)
            } else {
                Text("—").foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("tile.unknown")
    }
}

/// Subtle "updating" indicator beside a reading that is still the launch cache's.
struct BriturnUpdatingMark: View {
    var body: some View {
        ProgressView().controlSize(.small).accessibilityLabel("briturn.updating")
    }
}

/// A light's bulb at the leading edge of a row: the configured light symbol, in `tint` while the light
/// is lit and in the primary colour otherwise.
struct BriturnLightGlyph: View {
    let symbol: String
    let tint: Color?

    var body: some View {
        let m = GlowTheme.metrics.tile
        Image(systemName: symbol)
            .font(.system(size: m.glyphSize))
            .foregroundStyle(tint ?? Color.primary)
            .frame(width: m.iconSize, height: m.iconSize)
            .accessibilityHidden(true)
    }
}

struct BriturnRowView: View {
    @ObservedObject var model: BriturnModel
    let row: BriturnRow
    let group: BriturnGroup
    /// The configured light symbol and its lit colour (nil while the light is off); without a symbol
    /// the row has no bulb.
    var symbol: String?
    var tint: Color?

    @State private var showPage = false

    var body: some View {
        HStack {
            if let symbol { BriturnLightGlyph(symbol: symbol, tint: tint) }
            VStack(alignment: .leading) {
                Text(row.device.name)
                if !suffix.isEmpty {
                    Text(suffix)
                        .font(group.hasDuplicateName(row) ? .caption.monospaced() : .caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            // Only a problem is shown: red "Offline" (online is the normal case and needs no mark).
            if !row.device.online {
                Text("tile.offline")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.glow(.dangerText))
            }
            if row.supportsBrightness {
                Button { showPage = true } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("briturn.control.open")
            }
            if row.stale { BriturnUpdatingMark() }
            if row.canSwitch {
                if let on = row.isOn {
                    Toggle(row.device.name, isOn: binding(on))
                        .labelsHidden()
                        .disabled(model.busyID != nil)
                } else {
                    BriturnUnknownPower(loading: model.loading)
                }
            }
        }
        .sheet(isPresented: $showPage) { BriturnLightPage(model: model, target: .row(row.id)) }
    }

    private var suffix: String { row.idSuffix(length: model.idSuffixLength) }

    private func binding(_ on: Bool) -> Binding<Bool> {
        Binding(get: { on },
                set: { value in Task { await model.set(row, to: value) } })
    }
}
