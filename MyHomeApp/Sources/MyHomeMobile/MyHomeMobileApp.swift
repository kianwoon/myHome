import SwiftUI
import TuyaCloud

@main
struct MyHomeMobileApp: App {
    /// The same instance the Siri intents use, so both share one set of sessions.
    private let services = HomeServices.shared
    /// Day or Night by local time (the configured hours), whatever the system appearance.
    @StateObject private var dayPhase = DayPhaseClock()

    var body: some Scene {
        WindowGroup {
            RootView(services: services, session: services.session, briturn: services.briturn)
                // Navigation and selection carry no colour: colour is kept for what devices are doing.
                .tint(.primary)
                .toggleStyle(NeutralSwitchStyle())
                // The look follows local time (day or night wallpaper); with no configured hours it
                // follows the system appearance. Sheets inherit it. Font design as configured.
                .preferredColorScheme(dayPhase.scheme)
                .fontDesign(GlowTheme.fontDesign)
        }
    }
}

struct RootView: View {
    let services: HomeServices
    @ObservedObject var session: SessionModel
    @ObservedObject var briturn: BriturnModel

    /// True while the user asked for the accounts screen from Home.
    @State private var showAccounts = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        content
            // Back in front: sync with the other device. Here, not in the tabs, so Accounts syncs too.
            .task(id: scenePhase) {
                if scenePhase == .active { await services.sync?.sync() }
            }
    }

    @ViewBuilder private var content: some View {
        if case .configProblem(let failure) = session.phase {
            ConfigMissingView(failure: failure)
        } else if isRestoring {
            ProgressView().task { await services.ready() }
        } else if anyConnected && !showAccounts {
            MainTabView(services: services, session: session, onAccounts: { showAccounts = true })
        } else {
            AccountsView(session: session, briturn: briturn, models: services.models, sync: services.sync,
                         onDone: anyConnected ? { showAccounts = false } : nil)
        }
    }

    private var isRestoring: Bool {
        if case .restoring = session.phase { return true }
        if case .restoring = briturn.phase { return true }
        return false
    }

    private var anyConnected: Bool { isTuyaConnected || isBriturnConnected }

    private var isTuyaConnected: Bool {
        if case .signedIn = session.phase { return true }
        return false
    }

    private var isBriturnConnected: Bool {
        if case .signedIn = briturn.phase { return true }
        return false
    }
}
