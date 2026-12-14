import Foundation

/// The sections a room or device-type page is split into, in display order.
public enum HomeSection: String, CaseIterable, Sendable {
    case lights, power, fanAndCurtain, climate, speakers, other
}

/// One row on a page: a single device, or a light group shown as one row whose
/// members are the roster lights that share `Device.group`.
public enum HomeEntry: Identifiable, Hashable {
    case device(Device)
    case lightGroup(name: String, members: [Device])

    public var id: String {
        switch self {
        case .device(let device): return "device:" + device.id
        case .lightGroup(let name, _): return "group:" + name
        }
    }

    public var members: [Device] {
        switch self {
        case .device(let device): return [device]
        case .lightGroup(_, let members): return members
        }
    }

    /// The room this row belongs to: a device's own room, or the room every
    /// member of a group agrees on. Nil when unset or when members disagree.
    public var room: String? {
        let rooms = Set(members.map { $0.room.trimmingCharacters(in: .whitespacesAndNewlines) })
        guard rooms.count == 1, let room = rooms.first, !room.isEmpty else { return nil }
        return room
    }
}

/// Pure page model for the Mac window: which rows exist, which room and
/// section each belongs to. Light sources (categories whose devices form named
/// groups) and speaker sources are passed in by the app, never named here.
public struct HomeLayout {
    public let groupedLightCategories: Set<String>
    public let speakerCategories: Set<String>

    public init(groupedLightCategories: Set<String>, speakerCategories: Set<String>) {
        self.groupedLightCategories = Set(groupedLightCategories.map { $0.lowercased() })
        self.speakerCategories = Set(speakerCategories.map { $0.lowercased() })
    }

    public func section(for device: Device) -> HomeSection {
        let category = device.category.lowercased()
        if groupedLightCategories.contains(category) { return .lights }
        if speakerCategories.contains(category) { return .speakers }
        switch device.kind {
        case .light: return .lights
        case .plug: return .power
        case .fan, .curtain: return .fanAndCurtain
        case .climate, .purifier: return .climate
        case .speaker: return .speakers
        case .kettle, .unknown: return .other
        }
    }

    public func section(for entry: HomeEntry) -> HomeSection {
        switch entry {
        case .lightGroup: return .lights
        case .device(let device): return section(for: device)
        }
    }

    /// Every row: grouped lights collapse into one group row (members ordered
    /// by id), every other device is its own row. Ordered by display name.
    public func entries(_ devices: [Device]) -> [HomeEntry] {
        var groups: [String: [Device]] = [:]
        var rows: [HomeEntry] = []
        for device in devices {
            let group = device.group?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if groupedLightCategories.contains(device.category.lowercased()), !group.isEmpty {
                groups[group, default: []].append(device)
            } else {
                rows.append(.device(device))
            }
        }
        for (name, members) in groups {
            rows.append(.lightGroup(name: name, members: members.sorted { $0.id < $1.id }))
        }
        return rows.sorted { Self.sortKey($0) < Self.sortKey($1) }
    }

    /// Room names in use by any row, lights included, sorted.
    public func rooms(_ devices: [Device]) -> [String] {
        Array(Set(entries(devices).compactMap(\.room))).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    /// Non-empty sections of the given rows, in `HomeSection` order.
    public func sections(_ entries: [HomeEntry]) -> [(section: HomeSection, entries: [HomeEntry])] {
        let bySection = Dictionary(grouping: entries) { section(for: $0) }
        return HomeSection.allCases.compactMap { section in
            guard let rows = bySection[section], !rows.isEmpty else { return nil }
            return (section, rows)
        }
    }

    public func sections(inRoom room: String, devices: [Device]) -> [(section: HomeSection, entries: [HomeEntry])] {
        sections(entries(devices).filter { $0.room == room })
    }

    /// Light groups with no agreed room: listed apart so the user can place them once.
    public func unassignedLightGroups(_ devices: [Device]) -> [HomeEntry] {
        entries(devices).filter {
            if case .lightGroup = $0 { return $0.room == nil }
            return false
        }
    }

    private static func sortKey(_ entry: HomeEntry) -> String {
        switch entry {
        case .device(let device): return device.name.lowercased() + "\u{0}" + device.id
        case .lightGroup(let name, _): return name.lowercased()
        }
    }
}
