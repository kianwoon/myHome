import SwiftUI

/// Welcome screen on first launch and the "Accounts" screen from Home: one
/// card per cloud account, each with its own connect / sign-out. `onDone` is
/// set only when at least one account is connected (shows a Done button).
struct AccountsView: View {
    @ObservedObject var session: SessionModel
    @ObservedObject var briturn: BriturnModel
    /// The assistant's model settings; nil when the app config has none.
    let models: ModelSettingsStore?
    let onDone: (() -> Void)?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    header
                    tuyaCard
                    briturnCard
                    if let models = models {
                        NavigationLink {
                            ModelSettingsView(store: models, standalone: false)
                        } label: {
                            Label("accounts.model", systemImage: "cpu").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                    }
                    Text("accounts.privacy")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
                .padding()
                // On iPad the cards would stretch edge to edge: cap and centre them.
                .frame(maxWidth: session.settings?.home.formMaxWidth.map { CGFloat($0) } ?? .infinity)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("accounts.nav.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(onDone == nil ? .hidden : .automatic, for: .navigationBar)
            .toolbar {
                if let onDone = onDone {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("accounts.done", action: onDone)
                    }
                }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 6) {
            Text("accounts.title").font(.largeTitle.bold())
            Text("accounts.purpose")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 8)
    }

    private var tuyaCard: some View {
        let connected = isTuyaConnected
        return AccountCard(
            symbol: "fan.fill", name: "accounts.tuya.name", controls: "accounts.tuya.controls",
            status: connected ? .account(EmailMask.masked(session.knownEmail)) : .notConnected,
            onSignOut: connected ? { session.signOut() } : nil
        ) {
            SignInView(session: session)
        }
    }

    private var briturnCard: some View {
        let status: AccountCard<BriturnSignInView>.Status
        var onSignOut: (() -> Void)?
        switch briturn.phase {
        case .signedIn(let masked):
            status = .account(masked)
            onSignOut = { Task { await briturn.signOut() } }
        case .unavailable:
            status = .unavailable
        case .restoring, .signedOut:
            status = .notConnected
        }
        return AccountCard(
            symbol: "lightbulb.fill", name: "accounts.briturn.name", controls: "accounts.briturn.controls",
            status: status, onSignOut: onSignOut
        ) {
            BriturnSignInView(model: briturn)
        }
    }

    private var isTuyaConnected: Bool {
        if case .signedIn = session.phase { return true }
        return false
    }
}
