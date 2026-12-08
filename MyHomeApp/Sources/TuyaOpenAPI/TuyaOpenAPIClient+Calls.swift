import Foundation

/// The per-device calls the bridge makes (tinytuya `getstatus`, `sendcommand`,
/// `getconnectstatus`, `getfunctions`, `getdps`, rename and the spec fetch).
extension TuyaOpenAPIClient {
    /// Live status points (`iot-03/devices/{id}/status`). Returns the whole reply body.
    public func getstatus(_ deviceID: String) async throws -> OAJSON {
        try await getdevice(TuyaOpenAPIKeys.status, deviceID)
    }

    public func getfunctions(_ deviceID: String) async throws -> OAJSON {
        try await getdevice(TuyaOpenAPIKeys.functions, deviceID)
    }

    public func getproperties(_ deviceID: String) async throws -> OAJSON {
        try await getdevice(TuyaOpenAPIPaths.propertiesPart, deviceID)
    }

    /// The v1.1 specifications (status + functions with dp ids), success-checked.
    public func getdps(_ deviceID: String) async throws -> OAJSON {
        try await requireToken()
        try requireDeviceID(deviceID)
        let reply = try await platform(TuyaOpenAPIPaths.specificationsV11(deviceID), version: TuyaOpenAPIWire.version11)
        return try cloudChecked(reply)
    }

    /// The v1.1 specifications exactly as the bridge's `fetch_spec` requests them
    /// (a `cloudrequest` GET): the whole reply body, `success: false` included.
    public func specifications(_ deviceID: String) async throws -> OAJSON {
        try await cloudrequest(TuyaOpenAPIPaths.specifications(deviceID), action: TuyaOpenAPIWire.get)
    }

    /// Sends a command body: the bridge's `{"commands": [{"code", "value"}]}` or a bare list.
    public func sendcommand(_ deviceID: String, commands: OAJSON, uri: String? = nil) async throws -> OAJSON {
        try await requireToken()
        guard !deviceID.isEmpty, commands.isTruthy else {
            throw TuyaOpenAPIError.tinytuya(TuyaOpenAPIErrorNumber.params, TuyaOpenAPIWire.paramsCommand, config: config)
        }
        let reply = try await platform((uri ?? TuyaOpenAPIPaths.iotDevicesPrefix) + TuyaOpenAPIPaths.commandsPart(deviceID),
                                       action: TuyaOpenAPIWire.post, post: commands)
        return try cloudChecked(reply)
    }

    /// The bridge's shape: `{"commands": [{"code": code, "value": value}, ...]}`.
    public func sendCommands(_ deviceID: String, _ commands: [(code: String, value: OAJSON)]) async throws -> OAJSON {
        let items = commands.map {
            OAJSON.object(OAObject([(TuyaOpenAPIKeys.code, .string($0.code)), (TuyaOpenAPIKeys.value, $0.value)]))
        }
        return try await sendcommand(deviceID, commands: .object(OAObject([(TuyaOpenAPIKeys.commands, .array(items))])))
    }

    /// Whether the cloud sees the device online.
    public func getconnectstatus(_ deviceID: String) async throws -> Bool {
        try await requireToken()
        try requireDeviceID(deviceID)
        let reply = try await platform(TuyaOpenAPIPaths.device(deviceID))
        let body = try cloudChecked(reply)
        guard let online = body.result?[TuyaOpenAPIKeys.online]?.boolValue else { throw TuyaOpenAPIError.malformed("connect status") }
        return online
    }

    /// Renames through `PUT /v1.0/devices/{id}`; returns the reply body. The bridge
    /// counts it done only when `success` and `result` are both truthy (`renameSucceeded`).
    public func renameDevice(_ deviceID: String, name: String) async throws -> OAJSON {
        try await cloudrequest(TuyaOpenAPIPaths.deviceRoot(deviceID), action: TuyaOpenAPIWire.put,
                               post: .object(OAObject([(TuyaOpenAPIKeys.name, .string(name))])))
    }

    public nonisolated func renameSucceeded(_ reply: OAJSON) -> Bool {
        reply.isSuccess && (reply.result?.isTruthy ?? false)
    }

    // MARK: - Homes and rooms (the bridge's room map, `_primary_room_map`)

    /// `GET /v1.0/devices/{id}`: the device detail's `result` (carries `uid`), nil on a failure body.
    public func deviceDetail(_ deviceID: String) async throws -> OAJSON? {
        try await cloudrequest(TuyaOpenAPIPaths.deviceRoot(deviceID), action: TuyaOpenAPIWire.get).result
    }

    /// `GET /v1.0/users/{uid}/homes`: the homes list, nil on a failure body.
    public func userHomes(_ uid: String) async throws -> OAJSON? {
        try await cloudrequest(TuyaOpenAPIPaths.userHomes(uid), action: TuyaOpenAPIWire.get).result
    }

    /// `GET /v1.0/homes/{home}/rooms`: `{"rooms": [...]}`, nil on a failure body.
    public func homeRooms(_ homeID: String) async throws -> OAJSON? {
        try await cloudrequest(TuyaOpenAPIPaths.homeRooms(homeID), action: TuyaOpenAPIWire.get).result
    }

    /// `GET /v1.0/homes/{home}/rooms/{room}/devices`: the room's devices, nil on a failure body.
    public func roomDevices(homeID: String, roomID: String) async throws -> OAJSON? {
        try await cloudrequest(TuyaOpenAPIPaths.roomDevices(homeID, roomID), action: TuyaOpenAPIWire.get).result
    }

    // MARK: - Shared checks

    private func getdevice(_ part: String, _ deviceID: String) async throws -> OAJSON {
        try await requireToken()
        try requireDeviceID(deviceID)
        let reply = try await platform(TuyaOpenAPIPaths.deviceInfo(deviceID, part))
        return try cloudChecked(reply)
    }

    func requireDeviceID(_ deviceID: String) throws {
        guard !deviceID.isEmpty else {
            throw TuyaOpenAPIError.tinytuya(TuyaOpenAPIErrorNumber.params, TuyaOpenAPIWire.paramsDeviceID, config: config)
        }
    }

    /// tinytuya's `if not response_dict or not response_dict.get('success')` check,
    /// raised as `Error from Tuya Cloud: %r` with the server's `msg` kept on the error.
    func cloudChecked(_ reply: OAJSON?) throws -> OAJSON {
        if let reply = reply, reply.isSuccess { return reply }
        let shown: String
        if let reply = reply, reply.isTruthy {
            shown = OAJSON.pythonRepr(reply[TuyaOpenAPIKeys.msg] ?? .string(TuyaOpenAPIWire.unknownError))
        } else {
            shown = OAJSON.pythonRepr(string: TuyaOpenAPIWire.noResponse)
        }
        throw TuyaOpenAPIError.tinytuya(TuyaOpenAPIErrorNumber.cloud, TuyaOpenAPIWire.cloudErrorPrefix + shown,
                                        config: config, server: reply)
    }
}
