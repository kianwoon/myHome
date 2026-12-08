import SwiftUI

/// The signed-in app: Home, Rooms and Voice tabs over one shared HomeContext.
/// The Tuya home is created here (not per tab) so both tabs show the same state.
struct MainTabView: View {
    @ObservedObject var session: SessionModel
    @StateObject private var context: HomeContext
    let onAccounts: () -> Void

    init(session: SessionModel, briturn: BriturnModel, onAccounts: @escaping () -> Void) {
        self.session = session
        self.onAccounts = onAccounts
        _context = StateObject(wrappedValue: HomeContext(
            session: session, briturn: briturn, favorites: FavoritesStore(), assignments: RoomAssignments()))
    }

    var body: some View {
        // Settings are present whenever a session is: a config problem never reaches this view.
        if let layout = session.settings?.home {
            TabView {
                HomeView(context: context, layout: layout, onAccounts: onAccounts)
                    .tabItem { Label("tab.home", systemImage: "house") }
                RoomsTab(context: context, layout: layout)
                    .tabItem { Label("tab.rooms", systemImage: "square.grid.2x2") }
                VoiceTabPlaceholder()
                    .tabItem { Label("tab.voice", systemImage: "mic") }
            }
            .task(id: isTuyaConnected) { await context.syncTuya(connected: isTuyaConnected) }
        }
    }

    private var isTuyaConnected: Bool {
        if case .signedIn = session.phase { return true }
        return false
    }
}
