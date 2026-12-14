import HomeAgent
import SwiftUI

/// Which model the assistant talks to: the list of providers with the selected
/// one marked, Apple on-device's availability, and add / edit / delete.
/// `standalone` wraps it for a sheet (with a Done button); otherwise it is
/// pushed inside an existing navigation stack.
struct ModelSettingsView: View {
    @ObservedObject var store: ModelSettingsStore
    let standalone: Bool
    @State private var editing: ProviderForm?
    /// A provider the user tapped that still needs their OK to share.
    @State private var asking: ModelProvider?
    @Environment(\.dismiss) private var dismiss

    /// What the form sheet is editing: an existing provider or a new one.
    struct ProviderForm: Identifiable {
        let id = UUID()
        let provider: ModelProvider?
    }

    var body: some View {
        if standalone {
            NavigationStack { content.toolbar { done } }
        } else {
            content
        }
    }

    private var content: some View {
        List {
            GlowSection {
                ForEach(store.providers) { provider in row(provider) }
            } footer: {
                Text("model.settings.footer")
            }
            GlowSection {
                Button("model.add", systemImage: "plus") { editing = ProviderForm(provider: nil) }
            }
        }
        .glowForm()
        .navigationTitle("model.settings.title")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { form in ProviderFormView(store: store, editing: form.provider) }
        .sharingConsentAlert($asking) { provider in
            store.grantConsent(provider)
            store.select(provider.id)
        }
    }

    @ToolbarContentBuilder private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) { Button("accounts.done") { dismiss() } }
    }

    private func row(_ provider: ModelProvider) -> some View {
        Button {
            if provider.needsSharingConsent { asking = provider } else { store.select(provider.id) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.displayName).foregroundStyle(.primary)
                    Text(detail(provider)).font(.caption).foregroundStyle(status(provider))
                }
                Spacer()
                if provider.id == store.selectedID { Image(systemName: "checkmark").foregroundStyle(Color.primary) }
            }
        }
        .swipeActions {
            if provider.kind == .openAICompatible {
                Button("model.delete", role: .destructive) { store.delete(provider) }
                Button("model.edit") { editing = ProviderForm(provider: provider) }.tint(.blue)
                if !provider.needsSharingConsent {
                    Button("model.consent.revoke") { store.revokeConsent(provider) }.tint(.orange)
                }
            }
        }
    }

    private func detail(_ provider: ModelProvider) -> String {
        switch provider.kind {
        case .appleOnDevice:
            guard let why = store.appleUnavailable else { return String(localized: "model.apple.available") }
            return String(localized: "model.apple.unavailable \(AgentErrorText.reason(why))")
        case .openAICompatible:
            let model = provider.modelID ?? ""
            guard store.hasKey(provider) else { return String(localized: "model.noKey \(model)") }
            return provider.needsSharingConsent ? String(localized: "model.consent.needed \(model)") : model
        }
    }

    private func status(_ provider: ModelProvider) -> Color {
        switch provider.kind {
        // Only a problem is coloured (red); an available model is plain.
        case .appleOnDevice: return store.appleUnavailable == nil ? .secondary : Color.glow(.dangerText)
        case .openAICompatible: return store.hasKey(provider) ? .secondary : Color.glow(.dangerText)
        }
    }
}
