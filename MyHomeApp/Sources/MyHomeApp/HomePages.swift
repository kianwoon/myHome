// The pages of the native Mac window. Every page is a grouped Form of
// HomeRowView rows; the sidebar counts, the page contents and the summaries all
// come from HomeContent, so they cannot disagree. Rows keep HomeLayout's name
// order (no on-first reordering).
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
        case .scenes: return []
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
        case .room(let room): return room
        case .type(let kind): return kind.title
        }
    }

    /// "4 on · 14 devices", or "1 of 13 groups on · 26 lights" on a page of light groups.
    @MainActor
    static func summary(of page: HomePage, entries: [HomeEntry], store: DeviceStore) -> String {
        let on = entries.filter { store.isOn($0) }.count
        let devices = entries.reduce(0) { $0 + $1.members.count }
        let groups = entries.filter { if case .lightGroup = $0 { return true } else { return false } }
        if page == .type(.lights), !groups.isEmpty, groups.count == entries.count {
            return "\(on) of \(groups.count) groups on · \(devices) lights"
        }
        return "\(on) on · \(devices) device\(devices == 1 ? "" : "s")"
    }

    /// "1 of 3 on", plus the plugs' summed power ("3 of 6 on · 208.3 W") when any is reported.
    @MainActor
    static func sectionDetail(_ entries: [HomeEntry], store: DeviceStore) -> String {
        let on = entries.filter { store.isOn($0) }
        let text = "\(on.count) of \(entries.count) on"
        guard let watts = watts(of: on, store: store) else { return text }
        return text + " · " + watts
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

    var body: some View {
        Section {
            ForEach(entries) { entry in
                HomeRowView(entry: entry)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        selectedID = entry.id
                        onSelect()
                    }
                    .listRowBackground(selectedID == entry.id ? Color.accentColor.opacity(0.22) : nil)
            }
        } header: {
            HomeSectionHeader(title: title, detail: detail)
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

    private var entries: [HomeEntry] { HomeContent.entries(for: page, devices: store.devices) }

    var body: some View {
        switch page {
        case .scenes:
            ScenesSettingsView(services: AppServices.shared)
        case .overview:
            overview
        case .room(let room):
            if entries.isEmpty {
                ContentUnavailableView("No devices in \(room)", systemImage: RoomIcon.icon(for: room))
            } else {
                Form { sections(entries) }.formStyle(.grouped)
            }
        case .type(let kind):
            typePage(kind)
        }
    }

    // MARK: Overview

    private var overview: some View {
        let on = entries.filter { store.isOn($0) }
        return Form {
            // The strip, then (only when present) the "Save as scene…" offer and the last scheduled run's record.
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    SceneStrip()
                    SceneButtonsView(layout: .window)
                }
            }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            if !habits.suggestions.isEmpty {
                Section { HabitSuggestionsView(layout: .window) }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            if !on.isEmpty {
                let power = HomeContent.watts(of: on, store: store)
                let count = "\(on.count) device\(on.count == 1 ? "" : "s")"
                HomeRowsSection(title: "On now", detail: power.map { count + " · " + $0 } ?? count,
                                entries: on, selectedID: $selectedID, onSelect: onSelect)
            }
            Section { RoomCardsGrid { selectPage(.room($0)) } }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
        }
        .formStyle(.grouped)
    }

    // MARK: Room and type pages

    @ViewBuilder
    private func sections(_ rows: [HomeEntry]) -> some View {
        ForEach(HomeLayout.app.sections(rows), id: \.section) { group in
            HomeRowsSection(title: group.section.title,
                            detail: HomeContent.sectionDetail(group.entries, store: store),
                            entries: group.entries, selectedID: $selectedID, onSelect: onSelect)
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
            Form {
                if !unassigned.isEmpty {
                    Section {
                        Label("These light groups have no room on this Mac yet. Pick a room once in the details panel and they join that room’s page and Overview.",
                              systemImage: "info.circle")
                            .foregroundStyle(.secondary)
                    }
                    HomeRowsSection(title: "No room yet", detail: "\(unassigned.count) group\(unassigned.count == 1 ? "" : "s")",
                                    entries: unassigned, selectedID: $selectedID, onSelect: onSelect)
                }
                sections(rest)
            }
            .formStyle(.grouped)
        }
    }
}
