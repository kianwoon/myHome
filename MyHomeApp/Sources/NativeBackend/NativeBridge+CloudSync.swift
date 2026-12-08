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
    /// The account's devices, or the failure reply for a cloudsync/rescan caller.
    func cloudRoster() async -> CloudOutcome<[TuyaDevice]> {
        await cloud { try await $0.devices() }
    }

    /// Merges the cloud's identity fields onto the roster and adds devices only
    /// the cloud knows. With `prune`, a device the cloud no longer lists is
    /// marked missed and dropped after `pruneAfterMissedSyncs` in a row; only
    /// cloudsync treats absence as authority (rescan must not drop a LAN-known
    /// device because the cloud did not list it). Locally discovered categories
    /// are exempt. One roster write for the whole merge.
    func mergeCloudRoster(_ devices: [TuyaDevice], prune: Bool) throws -> CloudMergeCounts {
        var counts = CloudMergeCounts()
        let bridge = config.bridge
        let list = try roster.update { fresh in
            var seen = Set<String>()
            for device in devices where !device.id.isEmpty {
                seen.insert(device.id)
                var index = fresh.firstIndex { $0.objectValue?["id"]?.stringValue == device.id }
                if index == nil {
                    fresh.append(.pairs([
                        ("id", .string(device.id)), ("name", .string(device.name)), ("ip", .string("")),
                        ("version", .null), ("category", .string(device.category)), ("key", .string("")),
                        ("cloud", .bool(true))
                    ]))
                    index = fresh.count - 1
                    counts.added += 1
                }
                guard let at = index, case .object(var object) = fresh[at] else { continue }
                object["cloud"] = .bool(true)
                object["missedSyncs"] = .int(0)
                for field in bridge.cloudIdentityFields {
                    guard let value = Self.identityValue(device, field), !value.isEmpty else { continue }
                    if object[field] != .string(value) {
                        object[field] = .string(value)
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

    /// A cloud device's value for a roster identity field; nil for fields the
    /// App API roster does not carry (model, product_name).
    static func identityValue(_ device: TuyaDevice, _ field: String) -> String? {
        switch field {
        case "name": return device.name
        case "key": return device.key
        case "category": return device.category
        case "mac": return device.mac
        case "uuid": return device.uuid
        case "product_id": return device.productId
        case "icon": return device.icon
        default: return nil
        }
    }

    /// Overwrites roster rooms from the cloud's map; devices the cloud does not
    /// place keep their local room. Returns how many entries changed.
    func applyCloudRooms(_ mapping: [String: String]) throws -> Int {
        var updated = 0
        try roster.update { fresh in
            for index in fresh.indices {
                guard case .object(var object) = fresh[index], let id = object["id"]?.stringValue,
                      let room = mapping[id], !room.isEmpty, object["room"]?.stringValue != room else { continue }
                object["room"] = .string(room)
                fresh[index] = .object(object)
                updated += 1
            }
        }
        return updated
    }

    // MARK: - cloudsync

    func handleCloudSync() async -> TuyaJSONObject {
        switch await cloudRoster() {
        case .failed(let code, let hint):
            return Reply.failure(texts(.cloudRequestFailed) + code, hint: hint)
        case .value(let devices):
            guard !devices.isEmpty else { return Reply.failure(texts(.syncEmpty)) }
            let counts: CloudMergeCounts
            do { counts = try mergeCloudRoster(devices, prune: true) } catch { return writeFailure(error) }
            // Rooms are additive metadata: a failed fetch never undoes the merge.
            var rooms = 0
            if case .value(let mapping) = await cloud({ try await $0.roomMap() }), !mapping.isEmpty {
                rooms = (try? applyCloudRooms(mapping)) ?? 0
            }
            return Reply.ok([
                ("source", .string(Self.cloudSource)), ("renamed", .int(counts.renamed)),
                ("added", .int(counts.added)), ("pruned", .int(counts.pruned)),
                ("total", .int(counts.total)), ("rooms", .int(rooms))
            ])
        }
    }
}
