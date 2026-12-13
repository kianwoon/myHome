// Cloud groups of Briturn lights: read the membership, create a group, change its members, dismiss it.
// Paths and bodies follow Briturn's own app. A rejected call throws (`BriturnCloudError.server`); the
// caller shows it, nothing here retries.

import Foundation

public enum BriturnGroupEndpoint {
    public static let list = "/app/device/group/list"
    public static let relation = "/app/device/relation/list"
    public static let add = "/app/device/group/add"
    public static let update = "/app/device/group/update"
    public static let dismiss = "/app/device/group/dismiss"
}

/// One cloud group of a home: its id, name and member device ids.
public struct BriturnCloudGroup: Equatable, Sendable {
    public let id: Int
    public let name: String
    public let deviceIDs: [Int]

    public init(id: Int, name: String, deviceIDs: [Int]) {
        self.id = id
        self.name = name
        self.deviceIDs = deviceIDs
    }
}

/// The `briturnGroups` plist dictionary. Optional: absent, the light menu has no "Group lights...".
public struct BriturnGroupsConfig: Decodable, Equatable, Sendable {
    /// `icon` of a newly created group (the cloud's own "enum://group_..." form).
    public let defaultIcon: String

    public init(defaultIcon: String) { self.defaultIcon = defaultIcon }

    /// A blank icon is a config error naming the key only.
    public func validate() throws {
        guard !defaultIcon.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw BriturnCloudError.notConfigured(CodingKeys.defaultIcon.rawValue)
        }
    }

    private enum CodingKeys: String, CodingKey { case defaultIcon }
}

public enum BriturnGroupBody {
    /// `ids` are device ids as JSON numbers.
    public static func create(homeID: Int, name: String, deviceIDs: [Int], icon: String) -> [String: Any] {
        ["name": name, "homeId": homeID, "entityType": BriturnAddEndpoint.wifiEntityType,
         "ids": deviceIDs, "icon": icon, "resUrl": ""]
    }

    /// `ids` is the group's full new member list.
    public static func update(homeID: Int, groupID: Int, deviceIDs: [Int]) -> [String: Any] {
        ["homeId": homeID, "groupId": groupID, "ids": deviceIDs]
    }

    public static func dismiss(homeID: Int, groupID: Int) -> [String: Any] {
        ["groupId": groupID, "homeId": homeID]
    }
}

extension BriturnCloudClient {
    /// One call under the session lock.
    private func groupCall(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        await acquireSessionOperation()
        defer { releaseSessionOperation() }
        return try await authenticatedPost(path: path, body: body)
    }

    /// Every group of the home with its members.
    public func groupMembership(homeID: Int) async throws -> [BriturnCloudGroup] {
        await acquireSessionOperation()
        defer { releaseSessionOperation() }
        return try await loadGroups(homeID: homeID)
    }

    /// Creates a group and returns its id, or nil when the reply carried none.
    public func createGroup(homeID: Int, name: String, deviceIDs: [Int], icon: String) async throws -> Int? {
        let response = try await groupCall(BriturnGroupEndpoint.add,
                                           BriturnGroupBody.create(homeID: homeID, name: name, deviceIDs: deviceIDs, icon: icon))
        return Self.parseCreatedGroupID(response)
    }

    public func updateGroup(homeID: Int, groupID: Int, deviceIDs: [Int]) async throws {
        _ = try await groupCall(BriturnGroupEndpoint.update,
                                BriturnGroupBody.update(homeID: homeID, groupID: groupID, deviceIDs: deviceIDs))
    }

    public func dismissGroup(homeID: Int, groupID: Int) async throws {
        _ = try await groupCall(BriturnGroupEndpoint.dismiss, BriturnGroupBody.dismiss(homeID: homeID, groupID: groupID))
    }

    /// `data` is the new id itself, or an object holding `groupId`.
    static func parseCreatedGroupID(_ response: [String: Any]) -> Int? {
        if let id = BriturnCloudDevice.integer(response["data"]) { return id }
        return BriturnCloudDevice.integer((response["data"] as? [String: Any])?["groupId"])
    }

    /// Pure, defensive parser of `group/list` + `relation/list`: odd entries are skipped. Members keep
    /// the relation's order; a group the relation does not mention has none.
    static func parseGroups(groupList: [String: Any], relation: [String: Any]) -> [BriturnCloudGroup] {
        var order: [Int] = []
        var names: [Int: String] = [:]
        for item in groupList["data"] as? [[String: Any]] ?? [] {
            guard let id = BriturnCloudDevice.integer(item["groupId"]), names[id] == nil else { continue }
            names[id] = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            order.append(id)
        }
        var members: [Int: [Int]] = [:]
        let related = (relation["data"] as? [String: Any])?["group"] as? [[String: Any]] ?? []
        for group in related {
            guard let id = BriturnCloudDevice.integer(group["id"]), names[id] != nil else { continue }
            for child in group["children"] as? [[String: Any]] ?? [] {
                if let deviceID = BriturnCloudDevice.integer(child["id"]), !(members[id] ?? []).contains(deviceID) {
                    members[id, default: []].append(deviceID)
                }
            }
        }
        return order.map { BriturnCloudGroup(id: $0, name: names[$0] ?? "", deviceIDs: members[$0] ?? []) }
    }

    /// deviceId -> its named group; a light listed in two groups keeps the first.
    static func resolveGroups(_ groups: [BriturnCloudGroup]) -> [Int: BriturnCloudGroup] {
        var result: [Int: BriturnCloudGroup] = [:]
        for group in groups where !group.name.isEmpty {
            for deviceID in group.deviceIDs where result[deviceID] == nil { result[deviceID] = group }
        }
        return result
    }
}
