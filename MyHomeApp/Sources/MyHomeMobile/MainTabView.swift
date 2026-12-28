import SwiftUI

/// The app's top-level sections, as tabs (compact) or sidebar rows (regular).
enum MainSection: String, CaseIterable, Identifiable {
    case home, rooms, scenes, scheduler, voice

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .home: "tab.home"
        case .rooms: "tab.rooms"
        case .scenes: "tab.scenes"
        case .scheduler: "tab.scheduler"
        case .voice: "tab.voice"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .rooms: "square.grid.2x2"
        case .scenes: "sparkles"
        case .scheduler: "calendar.badge.clock"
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
    /// The Rooms section's navigation stack, so a sidebar room row can open that room.
    @State private var roomsPath = NavigationPath()
    /// The room open in the Rooms section, highlighted in the sidebar.
    @State private var openRoomID: String?
    /// False until the first activation, whose states the launch load reads.
    @State private var returningToForeground = false
    /// The window's frame (safe areas included), measured for the wallpaper photo; nil until laid out.
    @State private var windowFrame: CGRect?
    /// The one "My Room" scan, shared by the Home button and the iPad sidebar row.
    @StateObject private var myRoom = MyRoomModel()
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
                // A My Room scan never outlives the app's time in front.
                if scenePhase != .active { myRoom.cancel() }
                guard scenePhase == .active else { return }
                // Back in front: the same full refresh as pull-to-refresh, so
                // every device shows what changed meanwhile; then the regular
                // poll takes over until the app leaves again.
                if returningToForeground { await context.refresh(userInitiated: true, returning: true) }
                returningToForeground = true
                await context.pollWhileActive()
            }
            // Two rooms too close to call: ask which one.
            .confirmationDialog("myRoom.choose", isPresented: Binding(get: { !myRoom.choices.isEmpty },
                                                                      set: { if !$0 { myRoom.choices = [] } }),
                                titleVisibility: .visible) {
                ForEach(myRoom.choices) { choice in
                    Button(choice.name) { openRoom(choice.id) }
                }
            }
        }
    }

    /// The room's screen in the Rooms section, replacing whatever was open there (a sidebar room
    /// row, and My Room).
    private func openRoom(_ id: String) {
        roomsPath = NavigationPath([id])
        openRoomID = id
        section = .rooms
    }

    /// The My Room model while there are Bluetooth lights to listen for; nil hides the button.
    private var myRoomIfAvailable: MyRoomModel? { MyRoomModel.isAvailable(context) ? myRoom : nil }

    /// The My Room tap: scan, then open the room found.
    private func findMyRoom() {
        myRoom.find(context: context, open: openRoom)
    }

    /// Compact width (iPhone, narrow iPad window): the system tab bar, which iOS draws in its own
    /// glass. Each tab keeps its own navigation stack and state. The selected item takes the accent
    /// colour; it is set on the `TabView` only, and each tab's content resets it, so a button or
    /// switch inside a tab is not orange.
    private func tabLayout(_ layout: HomeLayout) -> some View {
        TabView(selection: $section) {
            ForEach(MainSection.allCases) { item in
                Tab(item.title, systemImage: item.symbol, value: item) {
                    // The scroll content ends clear of the floating tab bar (the system already insets it
                    // by the bar's safe area; this margin adds the plist's breathing room).
                    content(item, layout).tint(.primary)
                        .contentMargins(.bottom, GlowTheme.metrics.screen.tabBarClearance, for: .scrollContent)
                }
            }
        }
        .tint(GlowTheme.systemColour(named: GlowTheme.metrics.tabBar.accentName) ?? .primary)
    }

    /// Regular width (iPad): the sections in a sidebar, the chosen one in the detail column.
    private func sidebarLayout(_ layout: HomeLayout) -> some View {
        // A fixed sidebar column and the section beside it (docs/ios27-option-a/iPadHomeOptionA.dc.html), not
        // the system split view, whose sidebar chrome cannot be drawn to the mockup. Each section keeps
        // its own navigation stack.
        HStack(spacing: 0) {
            PadSidebar(context: context, layout: layout, selection: $section, onAccounts: onAccounts,
                       openRoomID: section == .rooms ? openRoomID : nil,
                       onRoom: openRoom,
                       myRoom: myRoomIfAvailable,
                       onMyRoom: {
                           // The answer (or its message) shows on Home, so start there.
                           section = .home
                           findMyRoom()
                       })
            content(section, layout)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // The wallpaper behind the whole window, the sidebar's glass included. It only changes down
        // the screen, so each section's own wallpaper (`glowScreen`) meets it without a seam.
        // This one fills the window itself, so it lays the photo out over its own frame.
        .background { GlowWallpaper().environment(\.wallpaperWindow, nil) }
        // A photo wallpaper is laid out once over the whole window, so every section's own wallpaper
        // shows its part of the same picture.
        .coordinateSpace(name: GlowWallpaper.windowSpace)
        .background {
            // Measured inside `ignoresSafeArea`: outside it the frame leaves the safe areas out, and the
            // photo stops short of the window's top and bottom.
            Color.clear
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(GlowWallpaper.windowSpace)) } action: { windowFrame = $0 }
                .ignoresSafeArea()
        }
        .environment(\.wallpaperWindow, windowFrame)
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
                     onOpenVoice: { section = .voice }, voice: services.voiceModel(),
                     myRoom: myRoomIfAvailable, onMyRoom: findMyRoom)
        case .rooms: RoomsTab(context: context, layout: layout, path: $roomsPath, openRoom: $openRoomID)
        case .scenes: ScenesView(scenes: services.scenes, runs: services.sceneRuns, context: context)
        case .scheduler: SchedulerView(schedules: services.schedules, context: context, layout: layout)
        case .voice: VoiceView(services: services)
        }
    }

    private var isTuyaConnected: Bool {
        if case .signedIn = session.phase { return true }
        return false
    }
}
