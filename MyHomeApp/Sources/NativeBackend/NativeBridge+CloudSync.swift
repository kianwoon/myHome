import Foundation
import TuyaCloud

/// What a cloud roster merge changed (bridge.py _merge_cloud_roster).
struct CloudMergeCounts: Equatable {
    var renamed = 0
    var added = 0
    var pruned = 0
    var total = 0
}

/// cloudsync and the cloud half of rescan: identity-field merge, prune after
/// missed syncs, rooms (bridge.py handle_cloudsync :2151, _merge_cloud_roster :1955).
extension NativeBridge {
    /// Merges the cloud's identity fields onto the roster and adds devices only
    /// the cloud knows. With `prune`, a device the cloud no longer lists is
    /// marked missed and dropped after `pruneAfterMissedSyncs` in a row; only
    /// cloudsync treats absence as authority (rescan must not drop a LAN-known
    /// device because the cloud did not list it). Locally discovered categories
    /// are exempt. One roster write for the whole merge.
    func mergeCloudRoster(_ devices: [CloudRosterDevice], prune: Bool) throws -> CloudMergeCounts {
        var counts = CloudMergeCounts()
        let bridge = config.bridge
        let list = try roster.update { fresh in
            var seen = Set<String>()
            for device in devices where !device.id.isEmpty {
                seen.insert(device.id)
                var index = fresh.firstIndex { $0.objectValue?["id"]?.stringValue == device.id }
                if index == nil {
                    fresh.append(.pairs([
                        ("id", .string(device.id)), ("name", .string(device.name.isEmpty ? device.id : device.name)),
                        ("ip", .string("")), ("version", .null), ("category", .string(device.category)),
                        ("key", .string("")), ("cloud", .bool(true))
                    ]))
                    index = fresh.count - 1
                    counts.added += 1
                }
                guard let at = index, case .object(var object) = fresh[at] else { continue }
                object["cloud"] = .bool(true)
                object["missedSyncs"] = .int(0)
                for field in bridge.cloudIdentityFields {
                    guard let value = device.fields[field], !value.isNull, value != .string("") else { continue }
                    if object[field] != value {
                        object[field] = value
                        if field == Self.nameField { counts.renamed += 1 }
                    }
                }
                fresh[at] = .object(object)
            }
            guard prune else { return }
            fresh = fresh.compactMap { record in
                guard case .object(var object) = record, let id = object["id"]?.stringValue else { return record }
                if seen.contains(id) { return record }
                if let category = object["category"]?.stringValue, bridge.sourceOwnedCategories.contains(category) {
                    return record
                }
                object["cloud"] = .bool(false)
                let missed = (object["missedSyncs"]?.pythonInt ?? 0) + 1
                object["missedSyncs"] = .int(missed)
                if missed >= bridge.pruneAfterMissedSyncs {
                    counts.pruned += 1
                    return nil
                }
                return .object(object)
            }
        }
        counts.total = list.count
        return counts
    }

    /// The roster field that carries a device's display name.
    static let nameField = "name"

    /// Brings roster rooms in line with the cloud. A device the cloud listed but a
    /// complete read places nowhere loses its room, as the iPhone and iPad show it;
    /// devices that are not the cloud's (`listed`) keep theirs. Returns how many changed.
    func applyCloudRooms(_ placements: TuyaRoomPlacements, listed: Set<String>) throws -> Int {
        var updated = 0
        try roster.update { fresh in
            for index in fresh.indices {
                guard case .object(var object) = fresh[index], let id = object["id"]?.stringValue else { continue }
                let current = object["room"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
                let room = listed.contains(id) && placements.isUnplaced(id) ? nil : placements.rooms[id] ?? current
                guard room != current else { continue }
                object["room"] = room.map { .string($0) }
                fresh[index] = .object(object)
                updated += 1
            }
        }
        return updated
    }

    // MARK: - cloudsync

    /// The App API roster is the hot path when an account is configured; IoT Core
    /// is the last resort when it cannot answer. Its failure is reported, but a
    /// local credential problem (no key, error 909) is never retried on the App API.
    func handleCloudSync() async -> TuyaJSONObject {
        var devices: [CloudRosterDevice] = []
        var source: String?
        if appAPI.isConfigured, let listed = await appRoster() {
            devices = listed
            source = Self.appAPISource
        }
        if source == nil {
            guard let client = iot.client() else { return cloudFailureReply(texts(.iotNotConfigured)) }
            switch await iotRoster(client) {
            case .value(let listed):
                devices = listed
                source = Self.iotSource
            case .failure(let failure):
                guard failure.allowsAppAPI, let listed = await appRoster() else {
                    return cloudFailureReply(failure.detail)
                }
                devices = listed
                source = Self.appAPISource
            }
        }
        guard !devices.isEmpty else { return Reply.failure(texts(.syncEmpty)) }
        let counts: CloudMergeCounts
        do { counts = try mergeCloudRoster(devices, prune: true) } catch { return writeFailure(error) }
        // Rooms are additive metadata: a failed fetch never undoes the merge.
        var rooms = 0
        if let placements = await roomPlacements(devices: devices, source: source ?? Self.appAPISource) {
            rooms = (try? applyCloudRooms(placements, listed: Set(devices.map(\.id)))) ?? 0
        }
        return Reply.ok([
            ("source", .string(source ?? Self.appAPISource)), ("renamed", .int(counts.renamed)),
            ("added", .int(counts.added)), ("pruned", .int(counts.pruned)),
            ("total", .int(counts.total)), ("rooms", .int(rooms))
        ])
    }
}
