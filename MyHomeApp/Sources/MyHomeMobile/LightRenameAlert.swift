import SwiftUI

/// "Rename" for one Briturn light: an alert with a text field, opened by setting `target` to the
/// light's id. The name is the user's own (`LightAliasStore`, on this device); an empty name, or
/// "Use original name", brings the cloud's name back.
struct LightRenameAlert: ViewModifier {
    @ObservedObject var model: BriturnModel
    @Binding var target: String?
    @State private var text = ""
    /// The light being renamed, kept while the alert is up (the binding clears `target` as it closes).
    @State private var lightID: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: target) { _, id in
                guard let id else { return }
                lightID = id
                text = model.namedRow(id: id)?.displayName ?? ""
            }
            .alert("device.rename", isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } })) {
                TextField("device.rename.prompt", text: $text)
                Button("device.rename.save") { if let lightID { model.setAlias(text, for: lightID) } }
                if let lightID, model.aliases[lightID] != nil {
                    Button("menu.light.resetName") { model.setAlias("", for: lightID) }
                }
                Button("common.cancel", role: .cancel) { }
            }
    }
}

extension View {
    /// Adds the light rename alert, shown while `target` holds a light's id.
    func lightRenameAlert(model: BriturnModel, target: Binding<String?>) -> some View {
        modifier(LightRenameAlert(model: model, target: target))
    }
}
