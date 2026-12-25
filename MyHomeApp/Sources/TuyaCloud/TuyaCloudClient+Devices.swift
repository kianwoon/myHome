import Foundation

extension TuyaCloudClient {
    // MARK: - Roster

    /// The account's devices in tinytuya devices.json shape. Logs in first
    /// when there is no session, or when a password session is older than the
    /// configured TTL; retries once after a server-side expiry.
    public func devices() async throws -> [TuyaDevice] {
        if sid == nil || (hasPassword && clock.now() - sidTime > config.sessionTTLSeconds) {
            guard hasPassword else { throw TuyaCloudError.session("NO_SESSION") }
            try await login()
        }
        do {
            return try await listDevices()
        } catch let error as TuyaCloudError where error.isSession {
            // A passwordless session cannot be refreshed without a new
            // emailed code, so report the expiry instead.
            sid = nil
            guard hasPassword else { throw error }
            try await login()
            return try await listDevices()
        }
    }

    private func listDevices() async throws -> [TuyaDevice] {
        try await rawDevices().compactMap { TuyaDevice.map($0) }
    }

    /// Every raw app device across the account's homes (unmapped).
    func rawDevices() async throws -> [TuyaJSONObject] {
        var devices: [TuyaJSONObject] = []
        let groups = try await api(TuyaCall("tuya.m.location.list", version: config.apiVersion))
        guard let homes = groups.arrayValue else { throw TuyaCloudError.badResponse() }
        for home in homes {
            guard let groupId = home.objectValue?["groupId"], groupId.isTruthy else { continue }
            let found = try await api(TuyaCall(
                "tuya.m.my.group.device.list", version: config.apiVersion,
                extraParams: [("gid", groupId)]))
            for device in found.arrayValue ?? [] {
                if let object = device.objectValue, object["devId"]?.isTruthy == true {
                    devices.append(object)
                }
            }
        }
        return devices
    }

    /// {device id: online} for the whole account from one list call.
    public func deviceOnline() async throws -> [String: Bool] {
        let devices = try await withSessionRetry { try await rawDevices() }
        var mapping: [String: Bool] = [:]
        for device in devices {
            guard let id = device["devId"]?.stringValue, !id.isEmpty,
                  let modules = device["moduleMap"]?.objectValue else { continue }
            let states = modules.members.compactMap { member -> TuyaJSON? in
                member.value.objectValue?["isOnline"]
            }
            if !states.isEmpty {
                mapping[id] = states.contains(.bool(true))
            }
        }
        return mapping
    }

    /// {device id: last report} from the same list call as `deviceOnline`: the device's last
    /// data report (`dpMaxTime`) and the power value the cloud kept. A device whose list entry
    /// carries neither is left out. `powerDpId` names the power data point of a device id.
    public func deviceReports(powerDpId: @Sendable (String) -> String) async throws -> [String: TuyaCloudReport] {
        let devices = try await withSessionRetry { try await rawDevices() }
        var mapping: [String: TuyaCloudReport] = [:]
        for device in devices {
            guard let id = device["devId"]?.stringValue, !id.isEmpty,
                  let report = TuyaCloudReport.parse(device, powerDpId: powerDpId(id)) else { continue }
            mapping[id] = report
        }
        return mapping
    }

    /// {device id: room name} from the home and room list calls. A failing
    /// room is skipped (as in Python); only the home list can throw.
    public func roomMap() async throws -> [String: String] {
        try await roomPlacements().rooms
    }

    /// `roomMap` plus whether every room answered. Only a complete read says that a device it
    /// leaves out is in no room.
    public func roomPlacements() async throws -> TuyaRoomPlacements {
        let locations = try await deviceCall(TuyaCall("tuya.m.location.list", version: config.apiVersion))
        guard let homes = locations.arrayValue else { throw TuyaCloudError.badResponse() }
        var mapping: [String: String] = [:]
        // An account with no home listed says nothing about where its devices are.
        var complete = !homes.isEmpty
        for home in homes {
            guard let groupId = home.objectValue?["groupId"], groupId.isTruthy else {
                complete = false
                continue
            }
            let roomList = try? await deviceCall(TuyaCall(
                "thing.m.room.list", version: Self.roomListVersion,
                payload: ["gid": groupId]))
            if roomList?.arrayValue == nil { complete = false }
            for room in roomList?.arrayValue ?? [] {
                guard let object = room.objectValue, let roomId = object["id"], !roomId.isNull,
                      let roomName = object["name"]?.stringValue, !roomName.isEmpty else { continue }
                let data = try? await deviceCall(TuyaCall(
                    "m.life.app.room.data.list", version: Self.roomDataVersion,
                    payload: ["roomId": roomId, "gid": groupId]))
                if data?.objectValue == nil { complete = false }
                for member in data?.objectValue?["deviceSortList"]?.arrayValue ?? [] {
                    guard let entry = member.objectValue, entry["bizType"] == .int(Self.roomDeviceBizType),
                          let deviceId = entry["bizId"]?.stringValue, !deviceId.isEmpty else { continue }
                    mapping[deviceId] = roomName
                }
            }
        }
        return TuyaRoomPlacements(rooms: mapping, complete: complete)
    }

    // MARK: - Device actions

    /// Dps keyed by dp id from the device detail call.
    public func deviceStatus(deviceId: String) async throws -> TuyaJSONObject {
        let result = try await deviceCall(TuyaCall(
            "thing.m.device.get", version: Self.deviceDetailVersion,
            payload: ["devId": .string(deviceId)]))
        guard let dps = result.objectValue?["dataPointInfo"]?.objectValue?["dps"]?.objectValue else {
            throw TuyaCloudError(code: "BAD_RESPONSE", number: TuyaErrorNumber.cloud)
        }
        return dps
    }

    /// The names the owner gave this device's datapoints in the Tuya app, by dp id
    /// (`dataPointInfo.dpName` of the device detail call). Empty when none were set.
    public func deviceDatapointNames(deviceId: String) async throws -> [String: String] {
        let result = try await deviceCall(TuyaCall(
            "thing.m.device.get", version: Self.deviceDetailVersion,
            payload: ["devId": .string(deviceId)]))
        return Self.datapointNames(fromDetail: result)
    }

    /// `dataPointInfo.dpName` of a device detail result, blank names dropped.
    static func datapointNames(fromDetail detail: TuyaJSON) -> [String: String] {
        guard let names = detail.objectValue?["dataPointInfo"]?.objectValue?["dpName"]?.objectValue else { return [:] }
        var result: [String: String] = [:]
        for member in names.members {
            if let name = TuyaDPSpec.cleanName(member.value.stringValue) { result[member.key] = name }
        }
        return result
    }

    /// The Bluetooth security key (`secKey`) from the device detail call; nil when the record has
    /// none. A secret: callers must never log it.
    public func deviceSecKey(deviceId: String) async throws -> String? {
        let result = try await deviceCall(TuyaCall(
            "thing.m.device.get", version: Self.deviceDetailVersion,
            payload: ["devId": .string(deviceId)]))
        return result.objectValue?["secKey"]?.stringValue
    }

    /// Publishes dp values exactly like the app (dps serialised compactly
    /// into a string field).
    public func publishDPS(deviceId: String, dps: TuyaJSONObject) async throws {
        let result = try await deviceCall(TuyaCall(
            "thing.m.device.dp.publish", version: config.apiVersion,
            payload: ["devId": .string(deviceId), "dps": .string(TuyaJSON.object(dps).compactString())]))
        if result == .bool(false) { throw TuyaCloudError(code: "DP_PUBLISH_FAILED") }
    }

    /// Renames one device upstream.
    public func renameDevice(deviceId: String, name: String) async throws {
        let result = try await deviceCall(TuyaCall(
            "thing.m.device.name.update", version: config.apiVersion,
            payload: ["devId": .string(deviceId), "name": .string(name)]))
        if result == .bool(false) { throw TuyaCloudError(code: "NAME_UPDATE_FAILED") }
    }

    /// Every named room of every home, in the server's order. Unlike `roomMap`, a failing room
    /// list throws: a picker must not offer a partial set as if it were complete.
    public func rooms() async throws -> [TuyaRoom] {
        let locations = try await deviceCall(TuyaCall("tuya.m.location.list", version: config.apiVersion))
        guard let homes = locations.arrayValue else { throw TuyaCloudError.badResponse() }
        var rooms: [TuyaRoom] = []
        for home in homes {
            guard let groupId = home.objectValue?["groupId"], groupId.isTruthy else { continue }
            let roomList = try await deviceCall(TuyaCall(
                "thing.m.room.list", version: Self.roomListVersion, payload: ["gid": groupId]))
            for room in roomList.arrayValue ?? [] {
                guard let object = room.objectValue, let roomId = object["id"]?.intValue,
                      let roomName = object["name"]?.stringValue, !roomName.isEmpty else { continue }
                rooms.append(TuyaRoom(id: roomId, name: roomName))
            }
        }
        return rooms
    }

    /// Moves one device into a room, as the Android SDK's `IThingRoom.addDevice` does. The server
    /// drops the previous room itself, so no source room is sent (docs/tuya-room-move.md).
    public func moveDevice(deviceId: String, toRoom roomId: Int) async throws {
        let result = try await deviceCall(TuyaCall(
            "thing.m.device.relation.save", version: Self.roomRelationVersion,
            payload: .object(TuyaJSONObject([
                ("bizId", .string(deviceId)), ("bizType", .int(Self.roomDeviceBizType)),
                ("parentId", .int(roomId)), ("parentType", .int(Self.roomParentType))
            ]))))
        if result == .bool(false) { throw TuyaCloudError(code: "ROOM_MOVE_FAILED") }
    }

    /// Newest logged change of one dp from the cloud dp history. `limit` and
    /// `lookbackSeconds` come from the caller.
    public func dpLastChange(deviceId: String, dpId: String, lookbackSeconds: Int,
                             limit: Int) async throws -> TuyaDPChange {
        let nowMs = Int(clock.now() * 1000)
        let payload: TuyaJSON = [
            "devId": .string(deviceId),
            "dpIds": .string(dpId),
            "offset": 0,
            "limit": .int(limit),
            "startTime": .string(String(nowMs - lookbackSeconds * 1000)),
            "endTime": .string(String(nowMs)),
            "sortType": "DESC"
        ]
        let result = try await deviceCall(TuyaCall(
            "tuya.m.smart.operate.all.log", version: config.apiVersion, payload: payload))
        guard let events = result.objectValue?["dps"]?.arrayValue else {
            throw TuyaCloudError.badResponse()
        }
        var newest: (stamp: Double, value: TuyaJSON?)?
        for event in events {
            guard let object = event.objectValue, let stamp = Self.number(object["timeStamp"]) else { continue }
            if newest == nil || stamp > newest!.stamp { newest = (stamp, object["value"]) }
        }
        let empty = TuyaDPChange(dpId: dpId, value: nil, at: nil)
        guard let latest = newest else { return empty }
        let flag: Bool
        switch latest.value {
        case .bool(let value)?: flag = value
        case .string(let text)?:
            switch text.lowercased() {
            case "true": flag = true
            case "false": flag = false
            default: return empty
            }
        default: return empty
        }
        return TuyaDPChange(dpId: dpId, value: flag, at: Int(latest.stamp))
    }

    private static func number(_ value: TuyaJSON?) -> Double? {
        switch value {
        case .int(let number)?: return Double(number)
        case .double(let number)?: return number
        default: return nil
        }
    }

    // Per-action protocol versions the app sends (not configurable).
    static let deviceDetailVersion = "4.1"
    static let roomListVersion = "3.0"
    static let roomDataVersion = "2.1"
    /// bizType of a device entry in a room's sort list.
    static let roomDeviceBizType = 6
    /// Device-to-room relation write, and the parent type code for a room (BizParentTypeEnum).
    static let roomRelationVersion = "1.0"
    static let roomParentType = 4
}
