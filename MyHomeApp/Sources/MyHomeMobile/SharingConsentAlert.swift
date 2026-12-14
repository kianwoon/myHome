import HomeAgent
import SwiftUI

/// Asks before MyHome first uses a provider that runs off the device: says what
/// is sent (the request, the conversation so far, rooms, device names and their
/// state) and to whom (the provider's name and host). Only "Allow" calls
/// `onAllow`; dismissing changes nothing and sends nothing.
struct SharingConsentAlert: ViewModifier {
    @Binding var pending: ModelProvider?
    let onAllow: (ModelProvider) -> Void

    func body(content: Content) -> some View {
        content.alert(title, isPresented: isPresented, presenting: pending) { provider in
            Button("model.consent.allow") { onAllow(provider) }
            Button("model.consent.deny", role: .cancel) {}
        } message: { provider in
            Text("model.consent.message \(provider.displayName) \(provider.resolvedBaseURL?.host ?? "")")
        }
    }

    private var title: Text {
        Text("model.consent.title \(pending?.displayName ?? "")")
    }

    private var isPresented: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }
}

extension View {
    /// Shows `SharingConsentAlert` while `pending` holds a provider.
    func sharingConsentAlert(_ pending: Binding<ModelProvider?>, onAllow: @escaping (ModelProvider) -> Void) -> some View {
        modifier(SharingConsentAlert(pending: pending, onAllow: onAllow))
    }
}
