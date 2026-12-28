// The pages of the native Mac window. Every page is a full-width scroll of
// grouped boxes (HomeGroupBox) of HomeRowView rows; the sidebar counts, the page contents and the summaries all
// come from HomeContent, so they cannot disagree. Rows keep HomeLayout's name
// order (no on-first reordering).
import HomeSchedules
import SwiftUI
import MyHomeCore

/// Which entries a page shows, and the summary lines built from them.
enum HomeContent {
    /// Sidebar order of the device types. Briturn lights are folded into Lights.
    static let types: [DeviceGroup] = [.lights, .fans, .plugs, .curtains, .climate, .other, .speakers]

    /// The type page a device belongs to (Briturn lights belong to Lights).
    static func type(of device: Device) -> DeviceGroup {
        if DeviceGroup.briturn.contains(device) { return .lights }
        return DeviceGroup.allCases.first { $0 != .briturn && $0.contains(device) } ?? .other
    }

    static func type(of entry: HomeEntry) -> DeviceGroup {
        switch entry {
        case .lightGroup: return .lights
        case .device(let device): return type(of: device)
        }
    }

    /// The type page a MYHOME_GROUP value names; "briturn" lands on Lights.
    static func launchType(_ name: String) -> DeviceGroup? {
        DeviceGroup.allCases.first { $0.title.lowercased() == name.lowercased() }.map { $0 == .briturn ? .lights : $0 }
    }

    static func entries(for page: HomePage, devices: [Device]) -> [HomeEntry] {
        let all = HomeLayout.app.entries(devices)
        switch page {
        case .overview: return all
        case .scenes, .scheduler: return []
        case .room(let room): return all.filter { $0.room == room }
        case .type(let kind): return all.filter { type(of: $0) == kind }
        }
    }

    /// Device count of a type, from the same entries its page shows.
    static func deviceCount(of kind: DeviceGroup, devices: [Device]) -> Int {
        entries(for: .type(kind), devices: devices).reduce(0) { $0 + $1.members.count }
    }

    static func title(of page: HomePage) -> String {
        switch page {
        case .overview: return "Overview"
        case .scenes: return "Scenes"
        case .scheduler: return SchedulerText.title.string
        case .room(let room): return room
        case .type(let kind): return kind.title
        }
    }

    /// "4 on · 14 devices", or "1 of 13 groups on · 26 lights" on a page of light groups.
    @MainActor
    static func summary(of page: HomePage, entries: [HomeEntry], store: DeviceStore) -> String {
        if let phrases = MacTheme.phrases {
            let counts = pageCounts(entries, store: store)
            return withUnknown(phrases.summary(on: counts.on, switchable: counts.switchable, open: counts.open,
                                               closed: counts.closed, offline: counts.offline), entries, store)
        }
        let on = entries.filter { store.isOn($0) }.count
        let devices = entries.reduce(0) { $0 + $1.members.count }
        let groups = entries.filter { if case .lightGroup = $0 { return true } else { return false } }
        if page == .type(.lights), !groups.isEmpty, groups.count == entries.count {
            return withUnknown("\(on) of \(groups.count) groups on · \(devices) lights", entries, store)
        }
        return withUnknown("\(on) on · \(devices) device\(devices == 1 ? "" : "s")", entries, store)
    }

    /// "1 on · 1 unknown": a device whose power is not confirmed is counted as unknown, never as off.
    @MainActor
    private static func withUnknown(_ text: String, _ entries: [HomeEntry], _ store: DeviceStore) -> String {
        guard let unknown = store.homeUnknownText(entries.flatMap(\.members)) else { return text }
        return text.isEmpty ? unknown : text + " · " + unknown
    }

    /// "1 of 3 on", plus the plugs' summed power ("3 of 6 on · 208.3 W") when any is reported.
    @MainActor
    static func sectionDetail(_ entries: [HomeEntry], store: DeviceStore) -> String {
        if let phrases = MacTheme.phrases {
            let counts = pageCounts(entries, store: store)
            let on = entries.filter { !$0.members.allSatisfy { $0.kind == .curtain } && store.isOn($0) }
            return withUnknown(phrases.sectionDetail(on: counts.on, switchableCount: counts.switchable, open: counts.open,
                                                     closed: counts.closed, offline: counts.offline,
                                                     watts: watts(of: on, store: store)), entries, store)
        }
        // Covers have no on/off: they are counted open or closed, as on the iPhone/iPad type cards.
        let covers = entries.flatMap(\.members).filter { $0.kind == .curtain }
        let switchable = entries.filter { !$0.members.allSatisfy { $0.kind == .curtain } }
        var parts: [String] = []
        if !switchable.isEmpty {
            let on = switchable.filter { store.isOn($0) }
            parts.append("\(on.count) of \(switchable.count) on")
            if let watts = watts(of: on, store: store) { parts.append(watts) }
        }
        let states = covers.compactMap { store.isOpen($0) }
        if !states.isEmpty {
            let open = states.filter { $0 }.count
            let closed = states.count - open
            parts.append(closed == 0 ? "All open" : open == 0 ? "All closed" : "\(open) open, \(closed) closed")
        }
        return withUnknown(parts.joined(separator: " · "), entries, store)
    }

    /// The iPhone's counts: switchable entries (on / total), curtains by position (a curtain with no
    /// reading counts as neither), and offline devices (a light group never counts offline itself).
    @MainActor
    private static func pageCounts(_ entries: [HomeEntry], store: DeviceStore)
        -> (on: Int, switchable: Int, open: Int, closed: Int, offline: Int) {
        let switchable = entries.filter { !$0.members.allSatisfy { $0.kind == .curtain } }
        let states = entries.flatMap(\.members).filter { $0.kind == .curtain }.compactMap { store.isOpen($0) }
        let single = entries.filter { if case .lightGroup = $0 { return false } else { return true } }
        let offline = single.flatMap(\.members).filter { store.isUnavailable($0) }.count
        let open = states.filter { $0 }.count
        return (switchable.filter { store.isOn($0) }.count, switchable.count, open, states.count - open, offline)
    }

    /// Summed power of the plugs among `entries` that are on, "208.3 W"; nil when none reports power.
    @MainActor
    static func watts(of entries: [HomeEntry], store: DeviceStore) -> String? {
        let readings = entries.flatMap(\.members)
            .filter { $0.kind == .plug && store.isOn($0) }
            .compactMap { store.state(for: $0).watts }
        guard !readings.isEmpty else { return nil }
        return String(format: "%.1f W", readings.reduce(0, +))
    }
}

/// A section of selectable rows. Selecting a row marks it with the accent colour,
/// like a native list row, and opens the details inspector.
struct HomeRowsSection: View {
    let title: String
    var detail: String?
    let entries: [HomeEntry]
    @Binding var selectedID: String?
    var onSelect: () -> Void = {}
    /// A room or type page: quiet device tiles are dimmed.
    var dimsQuiet = false
    /// Shown under the header; the tile look only.
    var accessory: HomeBrightnessBar?

    var body: some View {
        // The iPad tiles on the wallpaper wherever the look is configured; rows otherwise.
        if MacTheme.look != nil {
            HomeTilesSection(title: title, detail: detail, entries: entries, selectedID: $selectedID, onSelect: onSelect,
                             dimsQuiet: dimsQuiet, accessory: accessory)
        } else {
            rows
        }
    }

    private var rows: some View {
        HomeGroupBox(title: title, detail: detail) {
            ForEach(entries) { entry in
                HomeBoxRow(first: entry.id == entries.first?.id, selected: selectedID == entry.id) {
                    HomeRowView(entry: entry)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedID = entry.id
                            onSelect()
                        }
                }
            }
        }
    }
}

/// The detail of the window for the selected sidebar page.
struct HomePageView: View {
    @EnvironmentObject private var store: DeviceStore
    @ObservedObject private var habits: HabitAdvisor
    let page: HomePage
    @Binding var selectedID: String?
    let onSelect: () -> Void
    let selectPage: (HomePage) -> Void

    @MainActor
    init(page: HomePage, selectedID: Binding<String?>, onSelect: @escaping () -> Void, selectPage: @escaping (HomePage) -> Void) {
        self.page = page
        _selectedID = selectedID
        self.onSelect = onSelect
        self.selectPage = selectPage
        _habits = ObservedObject(wrappedValue: AppServices.shared.habits)
    }

    private var entries: [HomeEntry] { HomeContent.entries(for: page, devices: store.homeDevices) }

    var body: some View {
        switch page {
        case .scenes:
            ScenesSettingsView(services: AppServices.shared)
        case .scheduler:
            SchedulerPage(selectedID: $selectedID, onSelect: onSelect)
        case .overview:
            overview
        case .room(let room):
            if entries.isEmpty {
                ContentUnavailableView("No devices in \(room)", systemImage: RoomIcon.icon(for: room))
            } else {
                HomePageScroll { roomSections(room, entries) }
            }
        case .type(let kind):
            typePage(kind)
        }
    }

    // MARK: Overview

    private var overview: some View {
        let on = entries.filter { store.isOn($0) }
        return HomePageScroll {
            // The strip, then (only when present) the "Save as scene…" offer and the last scheduled run's record.
            VStack(alignment: .leading, spacing: 8) {
                SceneStrip()
                SceneButtonsView(layout: .window)
            }
            if !habits.suggestions.isEmpty {
                HabitSuggestionsView(layout: .window)
            }
            // One brightness bar for the whole home, under "On now". A fan's light can be on while
            // nothing counts as on; the bar then stands where that section would be.
            let brightness = HomeBrightnessBar(scope: "overview", devices: entries.flatMap(\.members))
            if !on.isEmpty {
                let power = HomeContent.watts(of: on, store: store)
                let count = "\(on.count) device\(on.count == 1 ? "" : "s")"
                HomeRowsSection(title: "On now", detail: power.map { count + " · " + $0 } ?? count,
                                entries: on, selectedID: $selectedID, onSelect: onSelect, accessory: brightness)
            } else {
                brightness
            }
            RoomCardsGrid { selectPage(.room($0)) }
            SortLightsOffer()
        }
    }

    // MARK: Room and type pages

    /// A room's sections with its brightness bar: in "Lights", or above the first section when the
    /// room has none (its only lights are on fans).
    @ViewBuilder
    private func roomSections(_ room: String, _ rows: [HomeEntry]) -> some View {
        let brightness = HomeBrightnessBar(scope: "room:" + room, devices: rows.flatMap(\.members))
        let hasLights = HomeLayout.app.sections(rows).contains { $0.section == .lights }
        if !hasLights { brightness }
        sections(rows, lightsAccessory: brightness)
    }

    @ViewBuilder
    private func sections(_ rows: [HomeEntry], lightsAccessory: HomeBrightnessBar? = nil) -> some View {
        ForEach(HomeLayout.app.sections(rows), id: \.section) { group in
            HomeRowsSection(title: group.section.title,
                            detail: HomeContent.sectionDetail(group.entries, store: store),
                            entries: store.quietLast(group.entries), selectedID: $selectedID, onSelect: onSelect,
                            dimsQuiet: true, accessory: group.section == .lights ? lightsAccessory : nil)
        }
    }

    @ViewBuilder
    private func typePage(_ kind: DeviceGroup) -> some View {
        let unassigned = kind == .lights ? HomeLayout.app.unassignedLightGroups(store.devices) : []
        let unassignedIDs = Set(unassigned.map(\.id))
        let rest = entries.filter { !unassignedIDs.contains($0.id) }
        if entries.isEmpty {
            ContentUnavailableView("No devices in \(kind.title)", systemImage: kind.icon)
        } else {
            HomePageScroll {
                if !unassigned.isEmpty {
                    SortLightsOffer()
                    HomeRowsSection(title: "No room yet", detail: "\(unassigned.count) group\(unassigned.count == 1 ? "" : "s")",
                                    entries: unassigned, selectedID: $selectedID, onSelect: onSelect)
                }
                sections(rest)
            }
        }
    }
}
