import SwiftUI

/// One thing that is on, as a room card draws it: its icon in the colour a lit tile gives it.
struct OnGlyph: Identifiable, Equatable {
    let id: String
    let symbol: String
    let tint: Color
}

/// What a room card says about the items it holds: a glyph for each item that is on, and whether
/// anything in it can be switched at all (a room of curtains has no "All off").
struct RoomStatus: Equatable {
    var on: [OnGlyph] = []
    var switchable = false
}

extension HomeContext {
    /// Unreachable, where a tile's state text reads "Offline": a device offline in the cloud and out of
    /// Bluetooth range, or a speaker that failed to answer. A light group's summary counts its own
    /// offline lights. One rule for the tiles and for every count of them.
    func isOffline(_ item: HomeItem) -> Bool {
        switch item {
        case .device(let row): return !isReachable(row)
        case .lights: return false
        case .speaker(let record): return speakers.isOn(record.id) == nil && speakers.hasFailed(record.id)
        case .cast(let record): return !casts.isReachable(record.id) && casts.hasFailed(record.id)
        }
    }

    /// The items that are on and whether any item has an on/off reading. Counts items, as the tiles
    /// are drawn: a light group is one.
    func roomStatus(_ items: [HomeItem], layout: HomeLayout) -> RoomStatus {
        var status = RoomStatus()
        for item in items {
            guard let on = isOn(item) else { continue }
            status.switchable = true
            if on, !isOffline(item) {
                status.on.append(OnGlyph(id: item.key, symbol: layout.icon(for: item), tint: iconColour(item, layout: layout)))
            }
        }
        return status
    }

    /// "4 on, 3 offline": the items on, then (only when there are any) the items offline; "All off"
    /// when nothing is on. Counts the same items the tiles show.
    func summaryText(_ items: [HomeItem]) -> String {
        let on = items.filter { isOn($0) == true && !isOffline($0) }.count
        let offline = items.filter { isOffline($0) }.count
        let first = on > 0 ? String(localized: "rooms.status.on \(on)") : String(localized: "rooms.allOff")
        guard offline > 0 else { return first }
        let second = String(localized: "rooms.status.offline \(offline)")
        return String(localized: "rooms.status.join \(first) \(second)")
    }

    /// Turns a room's switchable things all on, or all off when any is on. Does nothing while it is
    /// busy or has nothing to switch.
    /// Off when something that is not Keep on is on (`offersOff`), else on. Callers ask first before
    /// an off (`roomOffDialog`); turning on needs no confirmation.
    func switchRoom(_ room: HomeRoom) {
        guard canSwitch(room), !isBusy(room) else { return }
        let value = !offersOff(room)
        Task { await setRoom(room, to: value) }
    }

    /// Turns a room off and never on: what the confirmation dialog runs. Keep-on items stay on.
    func turnRoomOff(_ room: HomeRoom) {
        guard canSwitch(room), !isBusy(room) else { return }
        Task { await setRoom(room, to: false) }
    }
}
