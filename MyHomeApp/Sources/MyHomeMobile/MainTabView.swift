import SwiftUI

/// The app's top-level sections, as tabs (compact) or sidebar rows (regular).
enum MainSection: String, CaseIterable, Identifiable {
    case home, rooms, scenes, voice

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .home: "tab.home"
        case .rooms: "tab.rooms"
        case .scenes: "tab.scenes"
        case .voice: "tab.voice"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .rooms: "square.grid.2x2"
        case .scenes: "sparkles"
        case .voice: "mic"
        }
    }
}

/// The signed-in app: Home, Rooms and Voice tabs over one shared HomeContext.
/// The context belongs to `HomeServices` (not to a tab or this view), so the
/// tabs and the Siri intents all see the same state.
struct MainTabView: View {
    let services: HomeServices
    @ObservedObject var session: SessionModel
    @ObservedObject private var context: HomeContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The sidebar selection, restored with the scene.
    @SceneStorage("mainSection") private var section: MainSection = .home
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
            // One container at a time (tabs compact, sidebar regular), so the tasks below run once.
            Group {
                if sizeClass == .regular { sidebarLayout(layout) } else { tabLayout(layout) }
            }
            .task(id: isTuyaConnected) {
                await context.syncTuya(connected: isTuyaConnected)
                // Siri learns the current device and room names as phrase values.
                MyHomeShortcuts.updateAppShortcutParameters()
            }
            .task(id: scenePhase) {
                // Bluetooth scans only while the app is in front.
                context.briturn.setForeground(scenePhase == .active)
                context.tuyaBLE?.setForeground(scenePhase == .active)
                guard scenePhase == .active else { return }
                // Back in front: the same full refresh as pull-to-refresh, so
                // every device shows what changed meanwhile; then the regular
                // poll takes over until the app leaves again.
                if returningToForeground { await context.refresh(userInitiated: true) }
                returningToForeground = true
                await context.pollWhileActive()
            }
        }
    }

    /// Compact width (iPhone, narrow iPad window): the floating tab bar. The `TabView` still holds
    /// each section (so its navigation stack and state survive a tab change) but its own bar is hidden.
    private func tabLayout(_ layout: HomeLayout) -> some View {
        TabView(selection: $section) {
            ForEach(MainSection.allCases) { item in
                content(item, layout)
                    // Scroll content, and pages pushed from it, stop above the floating bar.
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        Color.clear.frame(height: FloatingTabBar.clearance)
                    }
                    // The hide request comes from each tab's content, which is where TabView reads it.
                    .toolbar(.hidden, for: .tabBar)
                    .tag(item)
            }
        }
        .overlay {
            // Placed from the screen's bottom edge (as the mockup measures it), not the safe area.
            FloatingTabBar(selection: $section)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea(edges: .bottom)
        }
        .tint(.primary)
    }

    /// Regular width (iPad): the sections in a sidebar, the chosen one in the detail column.
    private func sidebarLayout(_ layout: HomeLayout) -> some View {
        // A fixed sidebar column and the section beside it (docs/glow-mockup/iPadHome.dc.html), not the
        // system split view, whose sidebar chrome cannot be drawn to the mockup. Each section keeps
        // its own navigation stack.
        HStack(spacing: 0) {
            PadSidebar(context: context, layout: layout, selection: $section, onAccounts: onAccounts)
            content(section, layout)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { Color.glow(.background).ignoresSafeArea() }
        .tint(.primary)
    }

    /// One section on the Glow background (its lists and forms draw none of their own).
    private func content(_ item: MainSection, _ layout: HomeLayout) -> some View {
        sectionView(item, layout).glowScreen()
    }

    @ViewBuilder private func sectionView(_ item: MainSection, _ layout: HomeLayout) -> some View {
        switch item {
        case .home:
            HomeView(context: context, scenes: services.scenes, runs: services.sceneRuns, layout: layout, onAccounts: onAccounts,
                     onOpenVoice: { section = .voice })
        case .rooms: RoomsTab(context: context, layout: layout)
        case .scenes: ScenesView(scenes: services.scenes, runs: services.sceneRuns, context: context)
        case .voice: VoiceView(services: services)
        }
    }

    private var isTuyaConnected: Bool {
        if case .signedIn = session.phase { return true }
        return false
    }
}
