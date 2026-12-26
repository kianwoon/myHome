import Foundation
import HomeAgent

/// Something a spoken or typed name can point at: a device, a light group or a room.
enum HomeTarget {
    case item(HomeItem)
    case room(HomeRoom)

    /// Stable id (devices and groups use their item key; rooms are prefixed).
    var key: String {
        switch self {
        case .item(let item): return item.key
        case .room(let room): return Self.roomPrefix + room.id
        }
    }

    var name: String {
        switch self {
        case .item(let item): return item.title
        case .room(let room): return room.displayName
        }
    }

    /// Machine-readable kind used in tool results.
    var kind: String {
        switch self {
        case .item(.device): return "device"
        case .item(.lights): return "lightGroup"
        case .item(.speaker), .item(.cast): return "speaker"
        case .room: return "room"
        }
    }

    static let roomPrefix = "room:"
}

/// Name matching over everything the home contains, shared by the agent's
/// tools and the Siri entity query so both resolve a name the same way.
@MainActor
struct HomeTargets {
    let context: HomeContext

    /// Devices, light groups and rooms. A light group that is a room by itself
    /// is listed once (as the group) and the nameless "Other" bucket is left out.
    var all: [HomeTarget] {
        let rooms = context.rooms.filter { !Self.isStandalone($0) && $0.name != nil }
        return rooms.map(HomeTarget.room) + context.allItems.map(HomeTarget.item)
    }

    func target(key: String) -> HomeTarget? { all.first { $0.key == key } }

    /// Targets `name` points at (`SpokenNameMatch`: the name, part of it, or the
    /// name said with its room). An item that only repeats the name of the room
    /// it sits in is dropped in favour of the room.
    func find(name: String) -> [HomeTarget] {
        let everything = all
        let candidates = everything.map { target -> SpokenNameMatch.Candidate in
            var place: String?
            if case .item(let item) = target { place = roomName(of: item) }
            return SpokenNameMatch.Candidate(name: target.name, place: place)
        }
        let matches = SpokenNameMatch.indices(of: name, in: candidates).map { everything[$0] }
        let matchedRooms = matches.compactMap { target -> HomeRoom? in
            if case .room(let room) = target { return room }
            return nil
        }
        return matches.filter { target in
            guard case .item(let item) = target else { return true }
            return !matchedRooms.contains { room in
                Self.fold(room.displayName) == Self.fold(item.title) && room.items.contains { $0.key == item.key }
            }
        }
    }

    /// The room an item sits in; nil for a standalone group or the nameless bucket.
    func roomName(of item: HomeItem) -> String? {
        guard let room = context.rooms.first(where: { $0.items.contains { $0.key == item.key } }),
              !Self.isStandalone(room) else { return nil }
        return room.name
    }

    private static func isStandalone(_ room: HomeRoom) -> Bool {
        room.tuyaRoom == nil && room.devices.isEmpty && room.name != nil
    }

    static func fold(_ text: String) -> String {
        SpokenNameMatch.fold(text)
    }
}
