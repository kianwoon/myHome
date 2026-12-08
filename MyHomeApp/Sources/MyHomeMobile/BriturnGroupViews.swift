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
                Toggle(group.title, isOn: binding)
                    .labelsHidden()
                    .disabled(model.busyID != nil || group.controllable.isEmpty)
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

    private var binding: Binding<Bool> {
        Binding(get: { group.isOn },
                set: { value in Task { await model.set(group, to: value) } })
    }
}

struct BriturnRowView: View {
    @ObservedObject var model: BriturnModel
    let row: BriturnRow
    let group: BriturnGroup

    @State private var showPage = false

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(row.device.name)
                if !suffix.isEmpty {
                    Text(suffix)
                        .font(group.hasDuplicateName(row) ? .caption.monospaced() : .caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Image(systemName: row.device.online ? "circle.fill" : "circle")
                .foregroundStyle(row.device.online ? .green : .secondary)
                .accessibilityLabel(row.device.online ? "Online" : "Offline")
            if row.supportsBrightness {
                Button { showPage = true } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("briturn.control.open")
            }
            if row.canSwitch {
                Toggle(row.device.name, isOn: binding)
                    .labelsHidden()
                    .disabled(model.busyID != nil || row.isOn == nil)
            }
        }
        .sheet(isPresented: $showPage) { BriturnLightPage(model: model, target: .row(row.id)) }
    }

    private var suffix: String { row.idSuffix(length: model.idSuffixLength) }

    private var binding: Binding<Bool> {
        Binding(get: { row.isOn ?? false },
                set: { value in Task { await model.set(row, to: value) } })
    }
}
