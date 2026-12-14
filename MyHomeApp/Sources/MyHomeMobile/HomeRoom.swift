import CastControl
import Foundation
import KEFControl

/// Something with a tile: a Tuya device, a Briturn light group, a KEF speaker
/// or a Google Cast speaker.
enum HomeItem: Identifiable {
    case device(DeviceRow)
    case lights(BriturnGroup)
    case speaker(KEFSpeakerRecord)
    case cast(CastSpeakerRecord)

    /// Kind-prefixed, so a device, a group and a speaker never collide (favorites, ForEach).
    var key: String {
        switch self {
        case .device(let row): return "tuya:" + row.id
        case .lights(let group): return "briturn:" + group.id
        case .speaker(let record): return "speaker:" + record.id
        case .cast(let record): return "cast:" + record.id
        }
    }

    var id: String { key }

    var title: String {
        switch self {
        case .device(let row): return row.device.name
        case .lights(let group): return group.displayTitle
        case .speaker(let record): return record.name
        case .cast(let record): return record.name
        }
    }
}

/// What `HomeRoom.build` returns: the rooms, and the light groups no room claims. A group with no
/// valid assignment is never a room of its own; it is listed apart so the screens can say so.
struct HomeRoomList {
    var rooms: [HomeRoom]
    var unassignedGroups: [BriturnGroup]
}

/// One entry of the unified room list: a Tuya room (with any Briturn groups
/// and speakers assigned to it), a speaker standing alone, or the bucket of
/// devices no room claims.
struct HomeRoom: Identifiable {
    let id: String
    /// Nil is the Tuya bucket of devices no room claims.
    let name: String?
    /// The Tuya room name a group or speaker can be assigned to; nil for the other kinds.
    let tuyaRoom: String?
    let devices: [DeviceRow]
    let groups: [BriturnGroup]
    let speakers: [KEFSpeakerRecord]
    /// Google Cast speakers; they have no power state, so room switches never touch them.
    var casts: [CastSpeakerRecord] = []

    var displayName: String { name ?? String(localized: "rooms.other") }

    /// Where the Rooms tab lists it: Tuya rooms first, then speakers on their own,
    /// then devices no room claims.
    enum Section: Int, CaseIterable { case rooms, speakers, unassigned }
    var section: Section {
        if tuyaRoom != nil { return .rooms }
        return name == nil ? .unassigned : .speakers
    }
    var items: [HomeItem] {
        devices.map(HomeItem.device) + groups.map(HomeItem.lights) + speakers.map(HomeItem.speaker)
            + casts.map(HomeItem.cast)
    }

    /// Builds the one list of rooms. A group joins a Tuya room only through a stored assignment
    /// naming a room that exists right now; otherwise it is unassigned (not a room). A speaker
    /// joins a room by its own room name, otherwise it is its own entry. No names are compared.
    static func build(tuya: [RoomGroup], groups: [BriturnGroup], assignments: [String: String],
                      speakers: [KEFSpeakerRecord], casts: [CastSpeakerRecord] = []) -> HomeRoomList {
        let tuyaNames = Set(tuya.compactMap(\.room))
        var joined: [String: [BriturnGroup]] = [:]
        var alone: [BriturnGroup] = []
        for group in groups {
            if let room = assignments[group.id], tuyaNames.contains(room) {
                joined[room, default: []].append(group)
            } else {
                alone.append(group)
            }
        }
        var joinedSpeakers: [String: [KEFSpeakerRecord]] = [:]
        var aloneSpeakers: [KEFSpeakerRecord] = []
        for speaker in speakers {
            if tuyaNames.contains(speaker.room) {
                joinedSpeakers[speaker.room, default: []].append(speaker)
            } else {
                aloneSpeakers.append(speaker)
            }
        }
        var joinedCasts: [String: [CastSpeakerRecord]] = [:]
        var aloneCasts: [CastSpeakerRecord] = []
        for cast in casts {
            if tuyaNames.contains(cast.room) {
                joinedCasts[cast.room, default: []].append(cast)
            } else {
                aloneCasts.append(cast)
            }
        }
        var named = tuya.compactMap { entry -> HomeRoom? in
            guard let room = entry.room else { return nil }
            return HomeRoom(id: "tuya:" + room, name: room, tuyaRoom: room, devices: entry.rows,
                            groups: joined[room] ?? [], speakers: joinedSpeakers[room] ?? [],
                            casts: joinedCasts[room] ?? [])
        }
        named += aloneCasts.map {
            HomeRoom(id: "cast:" + $0.id, name: $0.name, tuyaRoom: nil, devices: [], groups: [], speakers: [], casts: [$0])
        }
        named += aloneSpeakers.map {
            HomeRoom(id: "speaker:" + $0.id, name: $0.name, tuyaRoom: nil, devices: [], groups: [], speakers: [$0])
        }
        named.sort { ($0.name ?? "").localizedStandardCompare($1.name ?? "") == .orderedAscending }
        if let rest = tuya.first(where: { $0.room == nil }) {
            named.append(HomeRoom(id: "tuya:", name: nil, tuyaRoom: nil, devices: rest.rows, groups: [], speakers: []))
        }
        return HomeRoomList(rooms: named, unassignedGroups: alone.sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        })
    }
}

/// How the Rooms tab groups what it lists; the user's choice, kept across launches.
enum RoomsGrouping: String, CaseIterable {
    case rooms, types
}

/// One section of the Rooms tab's "Types" grouping: every item of one device type,
/// wherever it lives. A Tuya device's type is its category's configured name; light
/// groups and speakers are types of their own; anything else is "Other".
struct HomeTypeGroup: Identifiable {
    enum Kind: Hashable {
        case named(String), lights, speakers, other
    }

    let kind: Kind
    let items: [HomeItem]
    var id: Kind { kind }

    static func kind(of item: HomeItem, types: [String: String]) -> Kind {
        switch item {
        case .device(let row): return types[row.device.category].map(Kind.named) ?? .other
        case .lights: return .lights
        case .speaker, .cast: return .speakers
        }
    }

    /// Named types alphabetically, then light groups, speakers and "Other";
    /// items by title within each.
    static func build(_ items: [HomeItem], types: [String: String]) -> [HomeTypeGroup] {
        let buckets = Dictionary(grouping: items) { kind(of: $0, types: types) }
        return buckets.map { kind, items in
            HomeTypeGroup(kind: kind, items: items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending })
        }
        .sorted { lhs, rhs in
            switch (lhs.kind, rhs.kind) {
            case (.named(let left), .named(let right)): return left.localizedStandardCompare(right) == .orderedAscending
            default: return lhs.rank < rhs.rank
            }
        }
    }

    private var rank: Int {
        switch kind {
        case .named: return 0
        case .lights: return 1
        case .speakers: return 2
        case .other: return 3
        }
    }
}
