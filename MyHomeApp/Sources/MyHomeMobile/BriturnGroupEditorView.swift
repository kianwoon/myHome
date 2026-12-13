import BriturnCloud
import SwiftUI

/// "Group lights...": tick the lights of one cloud group. Opened from a light tile's menu.
struct BriturnGroupEditorView: View {
    @ObservedObject var briturn: BriturnModel
    @StateObject private var model: BriturnGroupEditorModel
    @Environment(\.dismiss) private var dismiss

    init(briturn: BriturnModel, group: BriturnGroup) {
        self.briturn = briturn
        _model = StateObject(wrappedValue: BriturnGroupEditorModel(briturn: briturn, group: group)!)
    }

    var body: some View {
        NavigationStack {
            Form {
                if model.mode == .create {
                    Section {
                        TextField("group.editor.name", text: $model.name)
                            .disabled(model.saving)
                    }
                }
                Section {
                    ForEach(model.candidates) { row in lightRow(row) }
                }
                if model.canUngroup {
                    Section {
                        Button("group.editor.ungroup", role: .destructive) { model.confirmingUngroup = true }
                            .disabled(model.saving)
                    }
                }
            }
            .navigationTitle("group.editor.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") { dismiss() }.disabled(model.saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.saving || model.mode == .loading {
                        ProgressView()
                    } else {
                        Button("group.editor.save") {
                            Task { if await model.save() { dismiss() } }
                        }
                        .disabled(!model.canSave)
                    }
                }
            }
            .confirmationDialog("group.editor.ungroup.confirm", isPresented: $model.confirmingUngroup, titleVisibility: .visible) {
                Button("group.editor.ungroup", role: .destructive) {
                    Task { if await model.ungroup() { dismiss() } }
                }
            }
            .alert("group.editor.failed", isPresented: failureShown) {
                Button("accounts.done") { model.failure = nil }
            } message: {
                Text(model.failure ?? "")
            }
            .task { await model.prepare() }
        }
        .interactiveDismissDisabled(model.saving)
    }

    private var failureShown: Binding<Bool> {
        Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })
    }

    private func lightRow(_ row: BriturnRow) -> some View {
        let other = model.otherGroupName(of: row)
        return Button { model.toggle(row) } label: {
            HStack {
                Image(systemName: model.isTicked(row) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(model.isTicked(row) ? Color.accentColor : .secondary)
                VStack(alignment: .leading) {
                    Text(row.device.name)
                    if let other {
                        Text("group.editor.inOtherGroup \(other)").font(.caption).foregroundStyle(.secondary)
                    } else if !suffix(row).isEmpty {
                        Text(suffix(row)).font(.caption2.monospaced()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: row.device.online ? "circle.fill" : "circle")
                    .foregroundStyle(row.device.online ? .green : .secondary)
                    .accessibilityLabel(row.device.online ? "Online" : "Offline")
            }
        }
        .buttonStyle(.plain)
        .disabled(other != nil || model.saving)
    }

    private func suffix(_ row: BriturnRow) -> String { row.idSuffix(length: briturn.idSuffixLength) }
}
