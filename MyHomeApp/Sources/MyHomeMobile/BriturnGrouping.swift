import BriturnCloud
import Foundation

/// A Briturn light is "controllable" when it can be switched and is online
/// (cloud) or in Bluetooth range.
extension BriturnRow {
    var isControllable: Bool { canSwitch && (device.online || bleLive) }

    /// No reading, and neither the cloud nor Bluetooth can reach the light.
    var isUnreachable: Bool { isOn == nil && !device.online && !bleLive }

    /// Trailing `length` hex chars of the MAC, uppercased ("Downlight8A35"
    /// convention); empty when the light has no MAC.
    func idSuffix(length: Int) -> String {
        String(device.macAddress.suffix(max(length, 0))).uppercased()
    }
}

/// Lights that share a cloud group (or, failing that, a name).
struct BriturnGroup: Identifiable, Equatable {
    let title: String
    let rows: [BriturnRow]
    var id: String { Self.key(title) }

    var controllable: [BriturnRow] { rows.filter(\.isControllable) }
    var onCount: Int { rows.filter { $0.isOn == true }.count }
    /// Lights whose power is known; an unknown one counts as neither on nor off.
    var knownCount: Int { rows.filter { $0.isOn != nil }.count }
    /// True while any light still shows its launch-cache reading.
    var isStale: Bool { rows.contains(where: \.stale) }
    /// Group power reads "on" when any controllable light is on.
    var isOn: Bool { controllable.contains { $0.isOn == true } }
    /// Like `isOn`, but nil while no controllable light has reported (drawn as unknown, not off).
    var powerState: Bool? { controllable.contains { $0.isOn != nil } ? isOn : nil }
    /// Lights with no reading that neither the cloud nor Bluetooth can reach.
    var offlineCount: Int { offlineRows.count }
    /// The lights counted by `offlineCount`.
    var offlineRows: [BriturnRow] { rows.filter(\.isUnreachable) }
    /// The full detail for a light's page: "1 of 2 on, 1 offline". Every light counts toward the
    /// total, so an offline one is not hidden.
    var summary: String {
        guard knownCount > 0 else {
            return offlineCount == 0 ? String(localized: "tile.unknown") : String(localized: "tile.offlineOf \(offlineCount) \(rows.count)")
        }
        let base = HomeText.onOf(onCount, rows.count)
        return offlineCount == 0 ? base : String(localized: "tile.summary.offline \(base) \(offlineCount)")
    }

    /// The tile's one short status, by priority: a light that cannot be reached ("Offline" for a
    /// single light, "1 of 2 offline" for several), else how many are on. nil when no light has
    /// reported yet (the caller shows "Checking…").
    var tileProblem: String? {
        guard offlineCount > 0 else { return nil }
        return rows.count == 1 ? String(localized: "tile.offline") : String(localized: "tile.offlineOf \(offlineCount) \(rows.count)")
    }

    /// The name the user reads for the group: a lone light with no cloud group shows its own name
    /// (`BriturnRow.alias`); a cloud group keeps its name. `title` stays the identity.
    var displayTitle: String {
        if rows.count == 1, let row = rows.first, Self.key(title) == Self.key(row.device.name) { return row.displayName }
        return title
    }

    var supportsColour: Bool { controllable.contains(where: \.supportsColour) }
    var supportsWhite: Bool { controllable.contains(where: \.supportsWhite) }
    var supportsBrightness: Bool { controllable.contains(where: \.supportsBrightness) }

    /// The state the group's controls mirror: the first lit member showing a
    /// colour, else the first lit member that reports a level, else the first
    /// lit member, else the first with any state.
    var representativeState: BriturnState? {
        let states = controllable.compactMap(\.state)
        return states.first { $0.on && $0.hasColour } ?? states.first { $0.on && $0.brightnessPercent != nil }
            ?? states.first { $0.on } ?? states.first
    }

    /// Whether the name shown for `row` occurs more than once in this group.
    func hasDuplicateName(_ row: BriturnRow) -> Bool {
        rows.filter { Self.key($0.displayName) == Self.key(row.displayName) }.count > 1
    }

    /// Case- and whitespace-insensitive grouping key.
    static func key(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Groups by cloud group name, falling back to the light's own name.
    /// Groups sort by title, rows by name then MAC (localized standard compare).
    static func make(from rows: [BriturnRow]) -> [BriturnGroup] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var members: [String: [BriturnRow]] = [:]
        for row in rows {
            let group = row.device.groupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = group.isEmpty ? row.device.name : group
            let key = Self.key(title)
            if titles[key] == nil { titles[key] = title; order.append(key) }
            members[key, default: []].append(row)
        }
        return order.map { key in
            BriturnGroup(title: titles[key] ?? key, rows: (members[key] ?? []).sorted(by: rowOrder))
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private static func rowOrder(_ lhs: BriturnRow, _ rhs: BriturnRow) -> Bool {
        let byName = lhs.device.name.localizedStandardCompare(rhs.device.name)
        if byName != .orderedSame { return byName == .orderedAscending }
        if lhs.device.macAddress != rhs.device.macAddress { return lhs.device.macAddress < rhs.device.macAddress }
        return lhs.device.deviceID < rhs.device.deviceID
    }
}
