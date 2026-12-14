import HomeAgent
import SwiftUI

/// Add or edit an OpenAI-compatible provider. The API key goes to the Keychain
/// (never shown again; leave it blank when editing to keep the saved one).
/// Presets from the plist prefill the other fields.
struct ProviderFormView: View {
    @ObservedObject var store: ModelSettingsStore
    let editing: ModelProvider?
    @State private var name = ""
    @State private var baseURL = ""
    @State private var modelID = ""
    @State private var apiKey = ""
    @State private var useNow = true
    @State private var keyFailed = false
    @Environment(\.dismiss) private var dismiss

    private var presets: [HomeAgentSettings.Preset] { store.presets.filter { $0.kind == .openAICompatible } }

    var body: some View {
        NavigationStack {
            Form {
                if editing == nil && !presets.isEmpty {
                    GlowSection("model.form.preset") {
                        ForEach(presets, id: \.displayName) { preset in
                            Button(preset.displayName) { prefill(preset) }
                        }
                    }
                }
                GlowSection {
                    GlassTextField("model.form.name", text: $name)
                    GlassTextField("model.form.baseURL", text: $baseURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    GlassTextField("model.form.modelID", text: $modelID)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    GlassTextField(keyPlaceholder, text: $apiKey, secure: true)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: {
                    Text("model.form.keyFooter")
                }
                GlowSection { Toggle("model.form.use", isOn: $useNow) }
                if keyFailed { GlowSection { Text("model.form.keyFailed").foregroundStyle(Color.glow(.dangerText)) } }
            }
            .glowForm()
            .navigationTitle(editing == nil ? "model.add" : "model.edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("model.save", action: save).disabled(!isComplete)
                }
            }
            .onAppear(perform: load)
        }
    }

    private var keyPlaceholder: LocalizedStringKey {
        editing.map(store.hasKey) == true ? "model.form.keyKeep" : "model.form.key"
    }

    private var isComplete: Bool {
        ![name, baseURL, modelID].contains { $0.trimmed.isEmpty } && (editing != nil || !apiKey.trimmed.isEmpty)
    }

    private func load() {
        guard let provider = editing else { return }
        name = provider.displayName
        baseURL = provider.baseURL ?? ""
        modelID = provider.modelID ?? ""
        useNow = provider.id == store.selectedID
    }

    private func prefill(_ preset: HomeAgentSettings.Preset) {
        name = preset.displayName
        baseURL = preset.baseURL ?? ""
        modelID = preset.modelID ?? ""
    }

    private func save() {
        var provider = editing ?? .openAICompatible(displayName: "", baseURL: "", modelID: "")
        provider.displayName = name.trimmed
        provider.baseURL = baseURL.trimmed
        provider.modelID = modelID.trimmed
        if store.save(provider, apiKey: apiKey, select: useNow) { dismiss() } else { keyFailed = true }
    }
}
