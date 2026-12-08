import SwiftUI

/// The signed-in app: Home, Rooms and Voice tabs over one shared HomeContext.
/// The context belongs to `HomeServices` (not to a tab or this view), so the
/// tabs and the Siri intents all see the same state.
struct MainTabView: View {
    let services: HomeServices
    @ObservedObject var session: SessionModel
    @ObservedObject private var context: HomeContext
    @Environment(\.scenePhase) private var scenePhase
    /// False until the first activation, whose states the launch load reads.
    @State private var returningToForeground = false
    let onAccounts: () -> Void

    init(services: HomeServices, session: SessionModel, onAccounts: @escaping () -> Void) {
        self.services = services
        self.session = session
        self.onAccounts = onAccounts
        _context = ObservedObject(wrappedValue: services.context)
    }

    var body: some View {
        // Settings are present whenever a session is: a config problem never reaches this view.
        if let layout = session.settings?.home {
            TabView {
                HomeView(context: context, layout: layout, onAccounts: onAccounts)
                    .tabItem { Label("tab.home", systemImage: "house") }
                RoomsTab(context: context, layout: layout)
                    .tabItem { Label("tab.rooms", systemImage: "square.grid.2x2") }
                VoiceView(services: services)
                    .tabItem { Label("tab.voice", systemImage: "mic") }
            }
            .task(id: isTuyaConnected) {
                await context.syncTuya(connected: isTuyaConnected)
                // Siri learns the current device and room names as phrase values.
                MyHomeShortcuts.updateAppShortcutParameters()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                // Back in front: what changed meanwhile shows at once, then
                // the regular poll takes over until the app leaves again.
                if returningToForeground { await context.briturn.pollStates() }
                returningToForeground = true
                await context.pollWhileActive()
            }
        }
    }

    private var isTuyaConnected: Bool {
        if case .signedIn = session.phase { return true }
        return false
    }
}
