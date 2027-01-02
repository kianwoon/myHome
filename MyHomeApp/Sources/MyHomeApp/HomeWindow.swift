// The native Mac window: a sidebar (Overview, Scenes, Rooms, Device types,
// Settings), the selected page as a grouped Form, and a details inspector for
// the selected row. System colours and controls only; follows the Mac's light /
// dark setting. The command bar stays pinned under the window on every page.
import AppKit
import SwiftUI
import MyHomeCore

struct HomeWindow: View {
    @EnvironmentObject private var store: DeviceStore
    @ObservedObject private var scenes: SceneStore
    @ObservedObject private var controller: DeviceController
    @ObservedObject private var clock = DayPhaseClock.shared
    @State private var page: HomePage? = HomeWindow.launchPage
    /// The selected row's `HomeEntry.id`. Entries are looked up afresh on every
    /// render, so a room change made in the inspector never leaves a stale copy.
    @State private var selectedID: String? = HomeWindow.launchDeviceID.map { "device:" + $0 }
    @State private var showInspector = HomeWindow.launchDeviceID != nil
    @State private var addingSpeaker = false
    @State private var addingCastSpeaker = false
    /// The page's width beside the inspector, for InspectorWindowGrowth.
    @State private var pageWidth: CGFloat = 0
    /// The details panel's last width (it can be dragged), for the strip kept free in full screen.
    @State private var panelWidth: CGFloat = 0
    @State private var isFullScreen = false
    /// The content's fixed width while the panel opens, is open, or closes; nil otherwise.
    @State private var pinnedWidth: CGFloat?
    /// False while the window grows to open the panel; the panel's loads wait for it.
    @State private var panelSettled = true
    /// True while the window shrinks back after the panel closed. Longer than the pin, which goes as
    /// soon as the page has its width back.
    @State private var panelClosing = false

    /// Re-pin the content at the column's next width (full screen entered or left with the panel open).
    @State private var repinOnNextWidth = false

    /// The details panel's widths from MacTheme.plist `Glow.macPanel`.
    private var panel: MacGlowLook.MacPanel? { MacTheme.look?.macPanel }

    /// The strip kept free for the panel in full screen: its last width, else its ideal one.
    private var reservedStrip: CGFloat { panelWidth > 0 ? panelWidth : CGFloat(panel?.idealWidth ?? 0) }

    /// The detail column's width changed: report it for window growth, and release the pin once
    /// the panel is closed and the column is back to the pinned width (plus the strip in full screen).
    /// Widths as measured, taken into state once per run-loop turn (`measure`).
    @State private var measured = MeasuredWidths()

    /// Records a measured width and takes the latest ones into state on the next run-loop turn.
    /// While the panel slides, AppKit narrows the page column and restores it within the same layout
    /// pass, every frame: written straight into state, each such blip redrew the whole window and
    /// held up the next frame of the slide. Taken a turn later, only a width that stays changes state.
    private func measure(page: CGFloat? = nil, panel: CGFloat? = nil) {
        if let page { measured.page = page }
        if let panel { measured.panel = panel }
        guard !measured.scheduled else { return }
        measured.scheduled = true
        DispatchQueue.main.async {
            measured.scheduled = false
            if measured.panel > 0, measured.panel != panelWidth { panelWidth = measured.panel }
            if measured.page != pageWidth { columnWidth(measured.page) }
        }
    }

    private func columnWidth(_ width: CGFloat) {
        pageWidth = width
        // Evidence for "no tile re-wraps": a column width measured while the panel is open and the
        // content is not pinned would let the grid re-flow.
        if showInspector, pinnedWidth == nil, !repinOnNextWidth {
            AppLog.store.debug("panel: unpinned page width \(Int(width), privacy: .public)")
        }
        if repinOnNextWidth {
            repinOnNextWidth = false
            pinnedWidth = width
        }
        guard !showInspector, let pinned = pinnedWidth else { return }
        let tolerance = CGFloat(panel?.settleTolerance ?? 0)
        if width >= pinned + (isFullScreen ? reservedStrip : 0) - tolerance { pinnedWidth = nil }
    }

    /// Full screen entered or left: a pin from the other mode no longer fits. Drop it; with the
    /// panel open, pin again at the column's new width.
    private func fullScreenChanged(_ fullScreen: Bool) {
        guard fullScreen != isFullScreen else { return }
        isFullScreen = fullScreen
        pinnedWidth = nil
        panelClosing = false
        repinOnNextWidth = showInspector
    }
    @State private var searchText = ""
    /// A search result waiting for its page to appear: a page switch clears the selection, then this fills it.
    @State private var pendingID: String?
    @State private var confirmingRoomOff = false
    /// True while "Turn Room Off" waits for the latest Keep on list, before it asks.
    @State private var checkingRoomOff = false

    @MainActor
    init() {
        _scenes = ObservedObject(wrappedValue: AppServices.shared.scenes)
        _controller = ObservedObject(wrappedValue: AppServices.shared.controller)
    }

    // MARK: Launch hooks (diagnostics, same contract as the old dashboard)

    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// MYHOME_ROOM picks a room page, MYHOME_GROUP a device-type page ("briturn" lands on Lights).
    private static var launchPage: HomePage {
        if let room = environment["MYHOME_ROOM"], !room.isEmpty { return .room(room) }
        if let name = environment["MYHOME_GROUP"], let kind = HomeContent.launchType(name) { return .type(kind) }
        return .overview
    }

    /// MYHOME_DEVICE is a device id; its row (or its light group) opens in the inspector.
    private static var launchDeviceID: String? {
        environment["MYHOME_DEVICE"].flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: Derived state

    private var currentPage: HomePage { page ?? .overview }

    private var pageEntries: [HomeEntry] { HomeContent.entries(for: currentPage, devices: store.homeDevices) }

    private var selectedEntry: HomeEntry? {
        guard let id = selectedID else { return nil }
        let all = HomeLayout.app.entries(store.homeDevices)
        return all.first { $0.id == id } ?? all.first { entry in entry.members.contains { "device:" + $0.id == id } }
    }

    // MARK: Body

    var body: some View {
        // The voice / text command bar (CommandBarView.swift) sits below the whole split view, so the
        // sidebar ends above it and its foot (Settings) is never drawn under the bar.
        VStack(spacing: 0) {
            splitView
            CommandBarView(services: AppServices.shared)
        }
    }

    private var splitView: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 170, ideal: 210, max: 260)
                .safeAreaInset(edge: .bottom, spacing: 0) { SidebarSettingsButton() }
        } detail: {
            HomePageView(page: currentPage, selectedID: $selectedID,
                         // The selection renders first; the panel opens on the next turn, so its
                         // slide does not share a frame with the tile's own update.
                         onSelect: {
                             DispatchQueue.main.async {
                                 // Held before the panel exists, so its loads never start mid-slide.
                                 if !showInspector { panelSettled = false }
                                 showInspector = true
                             }
                         },
                         selectPage: { page = $0 })
                // While the panel slides in or out, the content keeps its width (the window or the
                // full-screen strip catches up underneath), so no tile re-wraps.
                .frame(width: pinnedWidth, alignment: .leading)
                // Full screen cannot grow: the panel's strip stays free, so opening it never moves a tile.
                .padding(.trailing, isFullScreen && !showInspector && pinnedWidth == nil ? reservedStrip : 0)
                // A zero minimum: the pinned width must never become the column's minimum (the split
                // view would then squeeze the sidebar and the panel, or grow the window back).
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
                .background(GeometryReader { geometry in
                    Color.clear.onChange(of: geometry.size.width, initial: true) { _, width in measure(page: width) }
                })
                .navigationTitle(HomeContent.title(of: currentPage))
                .navigationSubtitle(currentPage == .scenes || currentPage == .scheduler ? "" : HomeContent.summary(of: currentPage, entries: pageEntries, store: store))
                .toolbar { toolbarItems }
                .searchable(text: $searchText, prompt: "Search") {
                    // Choosing a suggestion opens that item; typing alone never jumps (a title can be the
                    // start of another one).
                    ForEach(searchMatches) { entry in
                        Button { reveal(entry) } label: {
                            Label(store.title(for: entry), systemImage: searchIcon(entry))
                        }
                    }
                }
                .onSubmit(of: .search) { if let first = searchMatches.first { reveal(first) } }
                .sheet(isPresented: $addingSpeaker) { AddKEFSpeakerView().environmentObject(store) }
                .sheet(isPresented: $addingCastSpeaker) { AddCastSpeakerView().environmentObject(store) }
                .inspector(isPresented: $showInspector) {
                    // Shown only for a selection: with nothing selected the panel closes (below).
                    Group {
                        if let entry = selectedEntry {
                            HomeInspector(entry: entry).id(entry.id)
                                .environment(\.panelSettled, panelSettled)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // On the wallpaper under the sidebar's tint, as the sidebar, not the system grey.
                    .homeWallpaperSidebar(clock.phase)
                    .background(GeometryReader { geometry in
                        Color.clear.onChange(of: geometry.size.width, initial: true) { _, width in
                            measure(panel: width)
                        }
                    })
                    .modifier(PanelColumnWidth(panel: panel))
                }
        }
        .modifier(InspectorWindowGrowth(isPresented: showInspector, pageWidth: pageWidth,
                                        onFullScreen: fullScreenChanged,
                                        onKeptWidth: { pinnedWidth = $0 },
                                        onCannotGrow: { pinnedWidth = nil },
                                        onClosed: {
                                            pinnedWidth = nil
                                            panelClosing = false
                                            AppLog.store.debug("panel: closed, pin released")
                                        },
                                        onWindowClosed: {
                                            showInspector = false
                                            pinnedWidth = nil
                                            panelClosing = false
                                        },
                                        onSettled: { panelSettled = true }))
        .onChange(of: showInspector) { _, open in
            // Opened another way (the toolbar): hold the panel's loads too.
            if open { panelSettled = false }
            // Pin the content at its width now; released once the panel has gone and the page is back.
            if open, pinnedWidth == nil { pinnedWidth = isFullScreen ? pageWidth - reservedStrip : pageWidth }
        }
        .homeWallpaperWindow(clock.phase)
        // A picture wallpaper is laid out with the panel's strip included, so the slide never moves it.
        .onChange(of: PanelStrip(width: reservedStrip, open: showInspector,
                                 moving: showInspector ? !panelSettled : panelClosing || pinnedWidth != nil),
                  initial: true) { old, panel in
            // Closing: held until the window reports it is back at its width. Not in full screen, which
            // never resizes, nor when the window itself closed (no pin then).
            let starts = old.open && !panel.open && pinnedWidth != nil && !isFullScreen && MacTheme.inspectorGrowsWindow
            if starts { panelClosing = true }
            WallpaperCanvas.shared.panel(strip: panel.width, open: panel.open, moving: panel.moving || starts)
        }
        .onChange(of: selectedID) { _, id in if id == nil { showInspector = false } }
        .task {
            // The bridge spawn can transiently fail (slow host, killed process).
            // Always fetch the roster at launch: BLE lights make `devices`
            // non-empty even when the roster never loaded.
            for _ in 0..<3 {
                await store.refresh()
                if !store.roster.isEmpty { break }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            // Tuya and Briturn launch loads run side by side, otherwise Briturn
            // statuses wait for the first poll cycle.
            async let tuya: Void = store.loadAllStatuses()
            await store.loadAllBriturnStatuses()
            await tuya
        }
        // A page switch renders the cached state at once; the store then re-reads
        // only the visible devices whose last read is stale, in the background.
        // The selection is cleared too: the inspector must not keep showing a device from another page.
        .onChange(of: page) { _, _ in
            selectedID = pendingID
            if pendingID != nil { showInspector = true }
            pendingID = nil
            noteSwitch()
        }
        .onAppear {
            store.startPolling()
            Task { if store.roster.isEmpty { await store.refresh() } }
        }
        .onDisappear { store.stopPolling() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await store.cloudSyncOnActivate() }
        }
    }

    // MARK: Search and room power

    private var searchMatches: [HomeEntry] {
        HomeEntryQueries.matches(HomeLayout.app.entries(store.homeDevices), query: searchText) { store.title(for: $0) }
    }

    private func searchIcon(_ entry: HomeEntry) -> String {
        entry.isLight ? DeviceKind.light.iconName : (entry.device?.kind.iconName ?? DeviceKind.unknown.iconName)
    }

    /// Opens an item: its room page, or its device-type page when it has no room, with the details panel.
    private func reveal(_ entry: HomeEntry) {
        searchText = ""
        let target: HomePage = entry.room.map { .room($0) } ?? entry.group.map { .type($0) } ?? .overview
        if target == currentPage {
            selectedID = entry.id
            showInspector = true
        } else {
            pendingID = entry.id
            page = target
        }
    }

    private var roomPageName: String? {
        if case .room(let name) = currentPage { return name }
        return nil
    }

    /// What "Turn Room Off" switches, and the names of what stays on (Keep on): only what is surely on, unless
    /// nothing is left to switch.
    private var roomOff: (targets: [HomeEntry], staying: [String]) {
        // An explicit Off also goes to a Tuya device whose value is not confirmed (it is never switched blind).
        let entries = HomeEntryQueries.entriesToTurnOff(in: pageEntries) { store.turnsOffWithRoom($0) }
        let selection = controller.keepOnSelection(entries, devices: \.members)
        let staying = selection.toSwitch.isEmpty ? selection.kept : selection.kept.filter { store.isOn($0) }
        return (selection.toSwitch, staying.map { store.title(for: $0) })
    }

    /// Asks before "Turn Room Off". The question names what goes off and what stays on, so the latest Keep on list
    /// comes first; by then the user may have left the room's page.
    private func askRoomOff(_ room: String) {
        checkingRoomOff = true
        controller.sync?.requestArrived()
        Task {
            await controller.sync?.latestForRequest()
            checkingRoomOff = false
            if roomPageName == room { confirmingRoomOff = true }
        }
    }

    /// The dialog's text: how many devices go off and, as on the iPhone, what stays on.
    private func roomOffMessage(_ room: String) -> String {
        let (targets, staying) = roomOff
        let count = HomeEntryQueries.deviceCount(of: targets)
        let going = targets.isEmpty ? nil : "\(count) device\(count == 1 ? "" : "s") in \(room) will be switched off."
        let kept = staying.isEmpty ? nil : "Staying on because of Keep on: \(ListFormatter.localizedString(byJoining: staying))."
        return [going, kept].compactMap { $0 }.joined(separator: " ")
    }

    private func noteSwitch() {
        store.dashboardDidSwitch(scope: HomeContent.title(of: currentPage), visible: pageEntries.flatMap(\.members))
    }

    // MARK: Sidebar

    private var sidebar: some View {
        let rooms = HomeLayout.app.rooms(store.homeDevices)
        return List(selection: $page) {
            Label("Overview", systemImage: "house").tag(HomePage.overview)
            Label("Scenes", systemImage: "play.circle")
                .badge(scenes.scenes.count)
                .tag(HomePage.scenes)
            Label(HomeContent.title(of: .scheduler), systemImage: "calendar.badge.clock").tag(HomePage.scheduler)
            if !rooms.isEmpty {
                Section("Rooms") {
                    ForEach(rooms, id: \.self) { room in
                        Label(room, systemImage: RoomIcon.icon(for: room))
                            .badge(store.deviceCount(inRoom: room))
                            .tag(HomePage.room(room))
                    }
                }
            }
            Section("Devices") {
                ForEach(HomeContent.types) { kind in
                    let count = HomeContent.deviceCount(of: kind, devices: store.homeDevices)
                    if count > 0 {
                        Label(kind.title, systemImage: kind.icon)
                            .badge(count)
                            .tag(HomePage.type(kind))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .homeWallpaperSidebar(clock.phase)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        // Also on every page while no speaker exists: the Speakers page is hidden then, so this is the way to add the first one.
        if currentPage == .type(.speakers) || HomeContent.deviceCount(of: .speakers, devices: store.devices) == 0 {
            ToolbarItem {
                Menu {
                    Button("Add Google Home…") { addingCastSpeaker = true }
                    Button("Add KEF Speaker…") { addingSpeaker = true }
                } label: { Label("Add Speaker", systemImage: "plus") }
            }
        }
        if let room = roomPageName {
            let off = roomOff
            ToolbarItem {
                Button { askRoomOff(room) } label: { Label("Turn Room Off", systemImage: "power") }
                .disabled(checkingRoomOff || (off.targets.isEmpty && off.staying.isEmpty))
                .help("Turn everything that is on in \(room) off")
                .confirmationDialog(off.targets.isEmpty ? "Nothing to turn off in \(room)" : "Turn off \(room)?",
                                    isPresented: $confirmingRoomOff) {
                    if off.targets.isEmpty {
                        Button("OK", role: .cancel) {}
                    } else {
                        Button("Turn Off", role: .destructive) {
                            let targets = roomOff.targets
                            Task { await store.dashboardAllOff(targets) }
                        }
                    }
                } message: {
                    Text(roomOffMessage(room))
                }
            }
        }
        ToolbarItem {
            Button { rescan() } label: {
                if store.isWorking {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(store.isWorking)
            .help("Rescan the network for devices (⌘R)")
        }
        ToolbarItem {
            Button { showInspector.toggle() } label: { Label("Details", systemImage: "sidebar.trailing") }
                .disabled(selectedEntry == nil)
                .help("Show or hide the details panel")
        }
    }

    /// The LAN rescan, plus Briturn's own discovery on pages that show lights.
    private func rescan() {
        let includesLights: Bool
        switch currentPage {
        case .type(let kind): includesLights = kind == .lights
        default: includesLights = true
        }
        Task {
            await store.rescan()
            if includesLights { await store.briturnScan() }
        }
    }
}

/// The details panel as the wallpaper canvas needs it (`WallpaperCanvas`).
private struct PanelStrip: Equatable {
    let width: CGFloat
    let open: Bool
    let moving: Bool
}

/// The latest measured page and panel widths, held outside SwiftUI state: writing them redraws
/// nothing. `scheduled` is true while a hand-over to state is pending.
final class MeasuredWidths {
    var page: CGFloat = 0
    var panel: CGFloat = 0
    var scheduled = false
}
