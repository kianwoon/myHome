import BriturnCloud
import Foundation

extension BriturnModel {
    /// Briturn is signed in and the plist has a `briturnGroups` section: "Group lights..." can be offered.
    var canGroupLights: Bool {
        guard settings?.briturnGroups != nil, client != nil, case .signedIn = phase else { return false }
        return true
    }
}

/// The "Group lights..." editor of one light tile: which lights of the home form one cloud group.
/// Lights in another cloud group are shown but never moved.
@MainActor
final class BriturnGroupEditorModel: ObservableObject {
    enum Mode: Equatable {
        /// Group ids are not known yet (an older cache); a refresh fills them in.
        case loading
        /// The tile has no usable group (gone, or its lights sit in different cloud groups): no save.
        case blocked
        /// The tile's lights share this cloud group: save updates it, "Ungroup" dismisses it.
        case existing(id: Int)
        /// No cloud group yet: save creates one.
        case create
    }

    /// A cloud write refused because a ticked light already belongs to a group.
    struct AlreadyGrouped: LocalizedError {
        var errorDescription: String? { String(localized: "group.editor.alreadyGrouped") }
    }

    let briturn: BriturnModel
    /// The tile's lights, by id: the tile itself can be renamed or re-keyed by a refresh.
    private let tileIDs: Set<String>
    private let homeID: Int
    private let title: String
    private let icon: String

    @Published var name: String
    @Published private(set) var ticked: Set<String> = []
    @Published private(set) var saving = false
    @Published var failure: String?
    @Published var confirmingUngroup = false

    init?(briturn: BriturnModel, group: BriturnGroup) {
        guard let icon = briturn.settings?.briturnGroups?.defaultIcon, let home = group.rows.first?.device.homeID else { return nil }
        self.briturn = briturn
        tileIDs = Set(group.rows.map(\.id))
        homeID = home
        title = group.title
        self.icon = icon
        name = group.title
        seed()
    }

    // MARK: - State

    private var tileRows: [BriturnRow] { briturn.rows.filter { tileIDs.contains($0.id) } }

    var mode: Mode {
        let rows = tileRows
        guard !rows.isEmpty else { return .blocked }
        if rows.contains(where: { $0.device.groupName != nil && $0.device.groupID == nil }) { return .loading }
        let ids = Set(rows.compactMap(\.device.groupID))
        if ids.isEmpty { return .create }
        if ids.count == 1, let id = ids.first, rows.allSatisfy({ $0.device.groupID == id }) { return .existing(id: id) }
        return .blocked
    }

    private var groupID: Int? {
        if case .existing(let id) = mode { return id }
        return nil
    }

    /// Every Briturn light of the tile's home, by name.
    var candidates: [BriturnRow] {
        briturn.rows.filter { $0.device.homeID == homeID && $0.device.supportsLighting }.sorted {
            let byName = $0.device.name.localizedStandardCompare($1.device.name)
            return byName == .orderedSame ? $0.device.deviceID < $1.device.deviceID : byName == .orderedAscending
        }
    }

    /// Name of the other cloud group `row` belongs to; nil when it is free or in the group being edited.
    func otherGroupName(of row: BriturnRow) -> String? {
        if let id = groupID, row.device.groupID == id { return nil }
        guard row.device.groupID != nil || row.device.groupName != nil else { return nil }
        return row.device.groupName ?? ""
    }

    func isTicked(_ row: BriturnRow) -> Bool { ticked.contains(row.id) }

    func toggle(_ row: BriturnRow) {
        guard !saving, otherGroupName(of: row) == nil else { return }
        if ticked.contains(row.id) { ticked.remove(row.id) } else { ticked.insert(row.id) }
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canSave: Bool {
        guard !saving, ticked.count >= 2 else { return false }
        switch mode {
        case .create: return !trimmedName.isEmpty
        case .existing: return true
        case .loading, .blocked: return false
        }
    }

    var canUngroup: Bool {
        if case .existing = mode { return !saving }
        return false
    }

    /// Ticks the tile's current members (the whole cloud group when it has one) and prefills the name.
    private func seed() {
        let free = candidates.filter { otherGroupName(of: $0) == nil }
        if let id = groupID {
            ticked = Set(free.filter { $0.device.groupID == id }.map(\.id))
        } else {
            ticked = Set(free.filter { tileIDs.contains($0.id) }.map(\.id))
        }
        name = title
    }

    /// Fills in missing group ids from the cloud when the lights came from an older cache.
    func prepare() async {
        guard mode == .loading else { return }
        await briturn.refresh()
        seed()
    }

    // MARK: - Writes

    /// Creates or updates the group; true when the cloud accepted it and the lights were reloaded.
    func save() async -> Bool {
        guard canSave, let client = briturn.client else { return false }
        let selected = briturn.rows.filter { ticked.contains($0.id) }.map(\.device.deviceID).sorted()
        saving = true
        defer { saving = false }
        do {
            switch mode {
            case .existing(let id):
                // `ids` is the full member list: keep members this editor does not list (non-light devices).
                let listed = Set(candidates.map(\.device.deviceID))
                let hidden = briturn.rows.filter { $0.device.groupID == id && !listed.contains($0.device.deviceID) }.map(\.device.deviceID)
                try await client.updateGroup(homeID: homeID, groupID: id, deviceIDs: (selected + hidden).sorted())
            case .create:
                // The cached group ids can be missing when the group read failed: check the cloud first.
                let taken = Set(try await client.groupMembership(homeID: homeID).flatMap(\.deviceIDs))
                guard taken.isDisjoint(with: selected) else { throw AlreadyGrouped() }
                _ = try await client.createGroup(homeID: homeID, name: trimmedName, deviceIDs: selected, icon: icon)
            case .loading, .blocked:
                return false
            }
        } catch {
            fail(error)
            return false
        }
        await briturn.refresh()
        return true
    }

    /// Dismisses the tile's cloud group; the lights stay.
    func ungroup() async -> Bool {
        guard canUngroup, let id = groupID, let client = briturn.client else { return false }
        saving = true
        defer { saving = false }
        do {
            try await client.dismissGroup(homeID: homeID, groupID: id)
        } catch {
            fail(error)
            return false
        }
        await briturn.refresh()
        return true
    }

    private func fail(_ error: Error) {
        if error is CancellationError { return }
        failure = (error as? AlreadyGrouped)?.errorDescription ?? BriturnModel.code(error)
    }
}
