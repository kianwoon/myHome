import BriturnCloud
import SwiftUI

/// "Group lights...": tick the lights of one cloud group. Opened from a light tile's menu.
struct BriturnGroupEditorView: View {
    @ObservedObject var briturn: BriturnModel
    @StateObject private var model: BriturnGroupEditorModel
    /// The configured light symbol, drawn at the leading edge of each light.
    let lightSymbol: String
    @Environment(\.dismiss) private var dismiss

    init(briturn: BriturnModel, group: BriturnGroup, lightSymbol: String) {
        self.briturn = briturn
        self.lightSymbol = lightSymbol
        _model = StateObject(wrappedValue: BriturnGroupEditorModel(briturn: briturn, group: group)!)
    }

    var body: some View {
        NavigationStack {
            Form {
                if model.mode == .create {
                    GlowSection {
                        GlassTextField("group.editor.name", text: $model.name)
                            .disabled(model.saving)
                    }
                }
                GlowSection {
                    ForEach(model.candidates) { row in lightRow(row) }
                }
                if model.canUngroup {
                    GlowSection {
                        Button("group.editor.ungroup", role: .destructive) { model.confirmingUngroup = true }
                            .foregroundStyle(Color.glow(.dangerText))
                            .disabled(model.saving)
                    }
                }
            }
            .glowForm()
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
                    .foregroundStyle(model.isTicked(row) ? Color.primary : Color.secondary)
                BriturnLightGlyph(symbol: lightSymbol, tint: nil)
                VStack(alignment: .leading) {
                    Text(briturn.displayName(of: row))
                    if let other {
                        Text("group.editor.inOtherGroup \(other)").font(.caption).foregroundStyle(.secondary)
                    } else if !suffix(row).isEmpty {
                        Text(suffix(row)).font(.caption2.monospaced()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                // Only a problem is marked: red "Offline" (online is the normal case).
                if !row.device.online {
                    Text("tile.offline")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.glow(.dangerText))
                }
            }
        }
        .buttonStyle(.plain)
        // A light in another group is dimmed but stays readable (a disabled button would grey its words).
        .allowsHitTesting(other == nil && !model.saving)
        .opacity(other == nil ? 1 : GlowTheme.metrics.glass.dimmedOpacity)
    }

    private func suffix(_ row: BriturnRow) -> String { row.idSuffix(length: briturn.idSuffixLength) }
}
