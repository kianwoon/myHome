import Foundation

/// The timer (schedule) routes `bridge.py`'s schedule handlers call through
/// `_cloud_reply`: each returns the reply's `result`, or throws the failure
/// reply whole (`TuyaOpenAPIError.body`, with the server `code`/`msg`).
extension TuyaOpenAPIClient {
    /// `GET /v1.0/devices/{id}/timers`: every category with its groups.
    public func listTimers(_ deviceID: String) async throws -> OAJSON {
        try await timerCall(TuyaOpenAPIPaths.timers(deviceID), nil, nil)
    }

    /// `GET .../timers/categories/{category}`.
    public func listTimers(_ deviceID: String, category: String) async throws -> OAJSON {
        try await timerCall(TuyaOpenAPIPaths.timerCategory(deviceID, category), nil, nil)
    }

    /// `POST .../timers` with the bridge's group body; `result` holds the new `group_id`.
    public func addTimer(_ deviceID: String, body: OAJSON) async throws -> OAJSON {
        try await timerCall(TuyaOpenAPIPaths.timers(deviceID), TuyaOpenAPIWire.post, body)
    }

    /// `PUT .../timers/groups/{group}`.
    public func updateTimerGroup(_ deviceID: String, group: String, body: OAJSON) async throws -> OAJSON {
        try await timerCall(TuyaOpenAPIPaths.timerGroup(deviceID, group), TuyaOpenAPIWire.put, body)
    }

    /// `DELETE .../timers/categories/{category}/groups/{group}`.
    public func deleteTimerGroup(_ deviceID: String, category: String, group: String) async throws -> OAJSON {
        try await timerCall(TuyaOpenAPIPaths.timerCategoryGroup(deviceID, category, group), TuyaOpenAPIWire.delete, nil)
    }

    /// `PUT .../timers/categories/{category}/groups/{group}/status` with `{"status": n}`
    /// (the bridge's toggle; 1 enables, 0 disables).
    public func setTimerGroupStatus(_ deviceID: String, category: String, group: String, status: Int) async throws -> OAJSON {
        try await timerCall(TuyaOpenAPIPaths.timerStatus(deviceID, category, group), TuyaOpenAPIWire.put,
                            .object(OAObject([(TuyaOpenAPIKeys.status, .int(status))])))
    }

    private func timerCall(_ path: String, _ action: String?, _ post: OAJSON?) async throws -> OAJSON {
        let reply = try await cloudrequest(path, action: action, post: post)
        guard reply.isSuccess else { throw TuyaOpenAPIError.raw(reply) }
        return reply.result ?? .null
    }
}
