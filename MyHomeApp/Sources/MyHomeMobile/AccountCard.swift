import SwiftUI

/// Masks an email for display: first character, an ellipsis, then the domain
/// (same shape as BriturnCloud's masked email).
enum EmailMask {
    static func masked(_ email: String) -> String {
        let parts = email.split(separator: "@", maxSplits: 1).map(String.init)
        guard parts.count == 2, let first = parts[0].first else { return email.isEmpty ? "" : "\u{2026}" }
        return "\(first)\u{2026}@\(parts[1])"
    }
}

/// One cloud account on the accounts screen: what it controls, whether it is
/// connected, and the connect (pushes `destination`) or sign-out action.
struct AccountCard<Destination: View>: View {
    enum Status {
        case notConnected
        case unavailable
        case account(String)
    }

    let symbol: String
    let name: LocalizedStringKey
    let controls: LocalizedStringKey
    let status: Status
    let onSignOut: (() -> Void)?
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.headline)
                    Text(controls).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
            }
            statusLine
            action
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder private var statusLine: some View {
        switch status {
        case .notConnected:
            Text("accounts.status.notConnected").font(.footnote).foregroundStyle(.secondary)
        case .unavailable:
            Text("accounts.status.unavailable").font(.footnote).foregroundStyle(.red)
        case .account(let masked):
            Label { Text(verbatim: masked) } icon: { Image(systemName: "checkmark.circle.fill") }
                .font(.footnote)
                .foregroundStyle(.green)
        }
    }

    @ViewBuilder private var action: some View {
        if let onSignOut = onSignOut {
            Button("accounts.signOut", role: .destructive, action: onSignOut)
                .buttonStyle(.bordered)
        } else if case .unavailable = status {
            EmptyView()
        } else {
            NavigationLink(destination: destination) {
                Text("accounts.connect").foregroundStyle(OnLook.foreground).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
