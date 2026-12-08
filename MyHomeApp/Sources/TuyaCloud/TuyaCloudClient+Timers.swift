import Foundation

extension TuyaCloudClient {
    /// All timer groups of a device, optionally filtered to one category,
    /// normalised to the IoT Core timers shape.
    public func timerList(deviceId: String, category: String? = nil) async throws -> [TuyaTimerEntry] {
        let result = try await deviceCall(TuyaCall(
            "thing.m.timer.all.list", version: Self.timerListVersion,
            payload: ["bizId": .string(deviceId), "type": .string(config.timerType)]))
        let entries = TuyaTimerEntry.normalise(result)
        guard let category = category else { return entries }
        return entries.filter { $0.categoryName == category }
    }

    /// Creates a timer group and returns its id. The app API answers an
    /// empty object on success, so the id is then recovered from the
    /// refreshed list (matching time and loops); empty when not found.
    public func timerAdd(deviceId: String, body: TuyaTimerBody) async throws -> String {
        let payload = try timerPayload(deviceId: deviceId, body: body)
        let result = try await deviceCall(TuyaCall(
            "thing.m.timer.group.add", version: config.timerVersion, payload: .object(payload)))
        var groupId = ""
        if let object = result.objectValue {
            for key in ["groupId", "group_id", "id"] {
                let candidate = TuyaTimerEntry.text(object[key])
                if !candidate.isEmpty {
                    groupId = candidate
                    break
                }
            }
        } else if let text = result.stringValue {
            groupId = text
        }
        if groupId.isEmpty {
            groupId = await findAddedGroup(deviceId: deviceId, body: body)
        }
        return groupId
    }

    /// Recovers the id of a just-added group from the refreshed list.
    private func findAddedGroup(deviceId: String, body: TuyaTimerBody) async -> String {
        guard let wantedTime = body.instruct.first?.time, !wantedTime.isEmpty,
              let entries = try? await timerList(deviceId: deviceId, category: body.category) else {
            return ""
        }
        for entry in entries {
            for group in entry.groups {
                for timer in group.timers where timer.time == wantedTime && timer.loops == body.loops {
                    return group.id
                }
            }
        }
        return ""
    }

    /// Replaces one timer group's content (time, loops, instruct).
    @discardableResult
    public func timerUpdate(deviceId: String, groupId: String, category: String,
                            body: TuyaTimerBody) async throws -> TuyaJSON {
        var payload = try timerPayload(deviceId: deviceId, body: body)
        payload["groupId"] = .string(groupId)
        if !category.isEmpty { payload["category"] = .string(category) }
        return try await deviceCall(TuyaCall(
            "thing.m.timer.group.update", version: config.timerVersion, payload: .object(payload)))
    }

    /// Deletes one timer group.
    @discardableResult
    public func timerRemove(deviceId: String, category: String, groupId: String) async throws -> TuyaJSON {
        try await deviceCall(TuyaCall(
            "thing.m.timer.group.remove", version: Self.timerGroupVersion,
            payload: [
                "bizId": .string(deviceId),
                "category": .string(category),
                "groupId": .string(groupId),
                "type": .string(config.timerType)
            ]))
    }

    /// Enables or disables one timer group.
    @discardableResult
    public func timerStatusUpdate(deviceId: String, groupId: String, category: String,
                                  enabled: Bool) async throws -> TuyaJSON {
        try await deviceCall(TuyaCall(
            "thing.m.timer.group.status.update", version: Self.timerGroupVersion,
            payload: [
                "bizId": .string(deviceId),
                "groupId": .string(groupId),
                "category": .string(category),
                "status": .int(enabled ? 1 : 0),
                "type": .string(config.timerType)
            ]))
    }

    /// IoT Core timer body -> app API group payload (member order matters:
    /// it is the signed byte order).
    private func timerPayload(deviceId: String, body: TuyaTimerBody) throws -> TuyaJSONObject {
        guard !body.loops.isEmpty, !body.timeZone.isEmpty else {
            throw TuyaCloudError(code: "INVALID_TIMER_BODY")
        }
        var payload = TuyaJSONObject([
            ("bizId", .string(deviceId)),
            ("category", .string(body.category)),
            ("loops", .string(body.loops)),
            ("timeZone", .string(body.timeZone)),
            ("type", .string(config.timerType)),
            ("instruct", .string(body.instructJSON()))
        ])
        if let alias = body.aliasName, !alias.isEmpty {
            payload["aliasName"] = .string(alias)
        }
        return payload
    }

    /// Timer list/remove/status calls use this version; add/update use
    /// the configured timer version.
    static let timerListVersion = "2.0"
    static let timerGroupVersion = "2.0"
}
