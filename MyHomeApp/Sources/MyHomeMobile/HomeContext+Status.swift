import HomeReach
import SwiftUI

/// Whether an empty room list can be believed.
enum RoomListing {
    /// Still being read, or an unanswered read is about to be run again.
    case pending
    /// The last read failed; the error lines say why.
    case failed
    case answered
}

extension HomeContext {
    var roomListing: RoomListing {
        if tuya?.loading == true || briturn.loading || tuya?.reach.retryDue == true { return .pending }
        if tuya?.reach.isOut == true || tuya?.errorCode != nil || briturn.errorCode != nil { return .failed }
        return .answered
    }
}

/// One thing that is on, as a room card draws it: its icon in the colour a lit tile gives it.
struct OnGlyph: Identifiable, Equatable {
    let id: String
    let symbol: String
    let tint: Color
}

/// One device type a card holds: its icon, and whether something of that type is on (or open).
/// `tint` is the status colour that fills the circle (a tile's lit icon); unused when nothing is lit.
struct TypeGlyph: Identifiable, Equatable {
    let id: String
    let symbol: String
    let lit: Bool
    let tint: Color
}

/// What a room or type card says about the items it holds: a glyph for each item that is on, one
/// glyph per type present, whether anything in it can be switched at all (a room of curtains has no
/// "All off"), and the counts the type card's state line is made of.
struct RoomStatus: Equatable {
    var on: [OnGlyph] = []
    var switchable = false
    var types: [TypeGlyph] = []
    /// Items with a position reading, by side of the configured closed threshold.
    var open = 0
    var closed = 0
    /// Items with a position dp and a live reading source but no reading yet: counted under neither open nor closed.
    var positionUnread = 0
    /// Tuya devices whose value is not live (unknown, or "was on"): never counted as on or as off.
    var unknown = 0
    /// Items with neither a power switch nor a position (their tile says "Controls").
    var controlsOnly = 0
    /// Speakers that failed to answer (a Tuya device is never "offline": it is unknown).
    var offline = 0
}

/// The state line of a type card: the main words (nil when there is nothing to say) and how many
/// items are offline, which the card draws apart, in red.
struct StateLine: Equatable {
    var text: String?
    var offline: Int
}

extension RoomStatus {
    /// What a type card says: "3 on" or "All off" for switchable items, "2 open, 2 closed" /
    /// "All open" / "All closed" for positioned ones (an item with no reading is counted under
    /// neither), joined with a comma; the offline count is left to the card to draw in red. A type
    /// with nothing readable falls back to what its tiles say.
    var stateLine: StateLine {
        var parts: [String] = []
        if switchable {
            parts.append(on.isEmpty ? String(localized: "rooms.allOff") : String(localized: "rooms.status.on \(on.count)"))
        }
        if open + closed > 0 {
            if closed == 0, positionUnread == 0 {
                parts.append(String(localized: "rooms.status.allOpen"))
            } else if open == 0, positionUnread == 0 {
                parts.append(String(localized: "rooms.status.allClosed"))
            } else {
                if open > 0 { parts.append(String(localized: "rooms.status.open \(open)")) }
                if closed > 0 { parts.append(String(localized: "rooms.status.closed \(closed)")) }
            }
        }
        // "1 unknown", worded by HomeReach: an unconfirmed device is not "off" and not "on".
        if unknown > 0 { parts.append(ReachText(.countUnknown, [.number(unknown)]).string) }
        if parts.isEmpty, controlsOnly > 0 { parts.append(String(localized: "tile.controls")) }
        let text = parts.first.map { first in
            parts.dropFirst().reduce(first) { String(localized: "rooms.status.join \($0) \($1)") }
        }
        return StateLine(text: text, offline: offline)
    }
}

extension HomeContext {
    /// Unreachable, where a tile's state text reads "Offline" in red on dimmed glass: a speaker that
    /// failed to answer. A Tuya device is never drawn offline (R3: no grey-out, no red banner); its
    /// reach shows as the tile's status words and glyph. A light group's summary counts its own
    /// offline lights. One rule for the tiles and for every count of them.
    func isOffline(_ item: HomeItem) -> Bool {
        switch item {
        case .device: return false
        case .lights: return false
        case .speaker(let record): return speakers.isOn(record.id) == nil && speakers.hasFailed(record.id)
        case .cast(let record): return !casts.isReachable(record.id) && casts.hasFailed(record.id)
        }
    }

    /// Open (above the configured threshold) or closed, for a device with a position and no power
    /// switch; nil for anything else, for a device that is unreachable, and while it has no reading
    /// or `positionCodes` / `closedAtPercent` are not configured.
    func isOpen(_ item: HomeItem, layout: HomeLayout) -> Bool? {
        guard case .device(let row) = item, hasLiveReading(row), let model = deviceModel(row), model.powerControl == nil,
              let codes = layout.positionCodes, let closedAt = layout.closedAtPercent else { return nil }
        return model.isOpen(codes: codes, closedAt: closedAt, inverted: layout.positionInverted ?? false)
    }

    /// How open a reachable device with a position and no power switch is (0...100, after
    /// `positionInverted`); nil for anything else or while it has no reading.
    func openPercent(_ item: HomeItem, layout: HomeLayout) -> Double? {
        guard case .device(let row) = item, hasLiveReading(row), let model = deviceModel(row), model.powerControl == nil,
              let codes = layout.positionCodes else { return nil }
        return model.openPercent(codes: codes, inverted: layout.positionInverted ?? false)
    }

    /// On, or open: what a card or tile draws as lit.
    func isLit(_ item: HomeItem, layout: HomeLayout) -> Bool {
        (isOn(item) == true && !isOffline(item)) || isOpen(item, layout: layout) == true
    }

    /// The items that are on, whether any item has an on/off reading, the counts behind a type card's
    /// state line, and one glyph per type present. Counts items, as the tiles are drawn: a light
    /// group is one.
    func roomStatus(_ items: [HomeItem], layout: HomeLayout) -> RoomStatus {
        var status = RoomStatus()
        for item in items {
            if isOffline(item) { status.offline += 1 }
            guard let on = isOn(item) else { countUnread(item, layout: layout, into: &status); continue }
            status.switchable = true
            if on, !isOffline(item) {
                status.on.append(OnGlyph(id: item.key, symbol: layout.icon(for: item), tint: statusColour(item, layout: layout)))
            }
        }
        status.types = typeGlyphs(items, layout: layout)
        return status
    }

    /// A device with no live on/off reading: unknown when it has a power switch (or nothing live to
    /// read its position from), else open, closed, or one of the "no reading" counts.
    private func countUnread(_ item: HomeItem, layout: HomeLayout, into status: inout RoomStatus) {
        guard case .device(let row) = item, let model = deviceModel(row) else { return }
        if model.powerControl != nil {
            status.unknown += 1
        } else if let codes = layout.positionCodes, model.hasPosition(codes: codes) {
            guard hasLiveReading(row) else { status.unknown += 1; return }
            switch isOpen(item, layout: layout) {
            case .some(true): status.open += 1
            case .some(false): status.closed += 1
            case .none: status.positionUnread += 1
            }
        } else if hasLiveReading(row) {
            status.controlsOnly += 1
        } else {
            status.unknown += 1
        }
    }

    /// One glyph per type of `items`: types with something lit first, then the most numerous (as
    /// `HomeContents` lists them). A lit type shows a lit item's icon and colour, else its first item's icon.
    private func typeGlyphs(_ items: [HomeItem], layout: HomeLayout) -> [TypeGlyph] {
        let groups = HomeTypeGroup.build(items, types: layout.categoryTypes ?? [:])
        let ranked = groups.enumerated().map { index, group -> (rank: [Int], glyph: TypeGlyph) in
            let litItem = group.items.first { isLit($0, layout: layout) }
            let shown = litItem ?? group.items[0]
            let glyph = TypeGlyph(id: String(describing: group.kind), symbol: layout.icon(for: shown), lit: litItem != nil,
                                  tint: litItem.map { statusColour($0, layout: layout) } ?? .clear)
            let count = group.items.reduce(0) { $0 + HomeContents.count(of: $1) }
            return (rank: [litItem == nil ? 1 : 0, -count, index], glyph: glyph)
        }
        return ranked.sorted { $0.rank.lexicographicallyPrecedes($1.rank) }.map(\.glyph)
    }

    /// "4 on, 3 offline": the state line of `roomStatus` (on / "All off" for switchable items, open /
    /// closed for curtains, both when mixed), then (only when there are any) the items offline. A page
    /// with nothing switchable and no position reading keeps "All off". Counts the same items the tiles show.
    func summaryText(_ items: [HomeItem], layout: HomeLayout) -> String {
        let status = roomStatus(items, layout: layout)
        let offline = status.offline
        let first = status.switchable || status.open + status.closed > 0 || status.unknown > 0
            ? (status.stateLine.text ?? String(localized: "rooms.allOff")) : String(localized: "rooms.allOff")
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
        if offersOff(room) { turnRoomOff(room) } else { Task { await setRoom(room, to: true) } }
    }

    /// Turns a room off and never on: what the confirmation dialog runs. Keep-on items stay on.
    func turnRoomOff(_ room: HomeRoom) {
        // An explicit off tries every device with a power switch, one that is not confirmed included.
        guard canSetPower(room), !isBusy(room) else { return }
        sync?.requestArrived()
        Task { await setRoom(room, to: false) }
    }
}
