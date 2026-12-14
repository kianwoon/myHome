import Foundation

// The cloud calls of the Bluetooth activation of an unbound Wi-Fi + BLE device (see
// docs/tuya-ble-activation.md). Every call is the same shape as the others (`a=<name>`, `v=<ver>`,
// postData JSON); the names and versions come from `TuyaActivationAPIConfig`, nothing is built in.
// Secrets (token, keys) are returned to the caller and never logged here.

/// API names and versions of the activation calls, and the secure-channel meta value. Supplied
/// by the host (decoded from its plist); there are no defaults.
public struct TuyaActivationAPIConfig: Sendable, Codable, Equatable {
    public var tokenAction: String
    public var tokenVersion: String
    public var authKeyAction: String
    public var authKeyVersion: String
    public var activateAction: String
    public var activateVersion: String
    public var metaAction: String
    public var metaVersion: String
    /// The key of the meta JSON object and its value text (itself JSON).
    public var metaKey: String
    public var metaValue: String
    public var removeAction: String
    public var removeVersion: String
    public var deviceAction: String
    public var deviceVersion: String
    /// Release of a stale binding (`m.thing.device.reset.key.get`) and the diagnostic bind-status call
    /// (`thing.m.device.bind.status.get`). Optional so an older config still decodes: without the reset
    /// pair the release stage reports a config error; without the bind-status pair it skips that call.
    public var resetKeyAction: String?
    public var resetKeyVersion: String?
    public var bindStatusAction: String?
    public var bindStatusVersion: String?

    public init(tokenAction: String, tokenVersion: String, authKeyAction: String, authKeyVersion: String,
                activateAction: String, activateVersion: String, metaAction: String, metaVersion: String,
                metaKey: String, metaValue: String, removeAction: String, removeVersion: String,
                deviceAction: String, deviceVersion: String, resetKeyAction: String? = nil,
                resetKeyVersion: String? = nil, bindStatusAction: String? = nil, bindStatusVersion: String? = nil) {
        self.resetKeyAction = resetKeyAction
        self.resetKeyVersion = resetKeyVersion
        self.bindStatusAction = bindStatusAction
        self.bindStatusVersion = bindStatusVersion
        self.tokenAction = tokenAction
        self.tokenVersion = tokenVersion
        self.authKeyAction = authKeyAction
        self.authKeyVersion = authKeyVersion
        self.activateAction = activateAction
        self.activateVersion = activateVersion
        self.metaAction = metaAction
        self.metaVersion = metaVersion
        self.metaKey = metaKey
        self.metaValue = metaValue
        self.removeAction = removeAction
        self.removeVersion = removeVersion
        self.deviceAction = deviceAction
        self.deviceVersion = deviceVersion
    }

    /// Throws a config error naming the first empty field.
    public func validate() throws {
        let required: [(String, String)] = [
            ("tokenAction", tokenAction), ("tokenVersion", tokenVersion),
            ("authKeyAction", authKeyAction), ("authKeyVersion", authKeyVersion),
            ("activateAction", activateAction), ("activateVersion", activateVersion),
            ("metaAction", metaAction), ("metaVersion", metaVersion),
            ("metaKey", metaKey), ("metaValue", metaValue),
            ("removeAction", removeAction), ("removeVersion", removeVersion),
            ("deviceAction", deviceAction), ("deviceVersion", deviceVersion)
        ]
        for (name, value) in required where value.trimmingCharacters(in: .whitespaces).isEmpty {
            throw TuyaCloudError.config(name)
        }
    }

    /// The reset-key call's name and version, or a config error naming the empty field.
    func resetKeyCall() throws -> (action: String, version: String) {
        try Self.pair(("resetKeyAction", resetKeyAction), ("resetKeyVersion", resetKeyVersion))
    }

    /// The bind-status call's name and version; nil when it is not configured (both empty), a config
    /// error when only one of the two is.
    func bindStatusCall() throws -> (action: String, version: String)? {
        let action = bindStatusAction?.trimmingCharacters(in: .whitespaces) ?? ""
        let version = bindStatusVersion?.trimmingCharacters(in: .whitespaces) ?? ""
        if action.isEmpty && version.isEmpty { return nil }
        return try Self.pair(("bindStatusAction", bindStatusAction), ("bindStatusVersion", bindStatusVersion))
    }

    private static func pair(_ action: (String, String?), _ version: (String, String?)) throws -> (action: String, version: String) {
        for (name, value) in [action, version] where (value ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            throw TuyaCloudError.config(name)
        }
        return (action.1 ?? "", version.1 ?? "")
    }
}

/// A home of the account, as `tuya.m.location.list` lists it.
public struct TuyaActivationHome: Sendable, Equatable {
    public let id: String
    public let name: String
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// The answer of the activation call. Holds the device's keys: printed redacted.
public struct TuyaActivationResult: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let devId: String
    public let localKey: String
    public let secKey: String
    public let resultCode: String
    public let relyCloud: Bool
    public let errorCode: String?
    /// Compact JSON of `schema`, `schemaId`, `capability`, `resetFactory`, `stdTimeZone`, `timeZone`
    /// and `dstIntervals` when present, exactly as the cloud typed them.
    public let fields: [String: String]

    public var description: String { "TuyaActivationResult(resultCode: \(resultCode), keys: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [Mirror.Child](), displayStyle: .struct) }
}

/// The keys of the device record. Secrets: printed redacted.
public struct TuyaActivationDeviceKeys: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let localKey: String
    public let secKey: String?
    public var description: String { "TuyaActivationDeviceKeys(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [Mirror.Child](), displayStyle: .struct) }
}

/// The activation calls. `TuyaCloudClient` implements them; the app's service protocol inherits it.
public protocol TuyaActivationService: Sendable {
    func activationHomes() async throws -> [TuyaActivationHome]
    func activationToken(homeId: String, timeZone: String, api: TuyaActivationAPIConfig) async throws -> String
    func activationAuthKey(uuid: String, api: TuyaActivationAPIConfig) async throws -> (key: String, iv: String)
    func activationActivate(fields: [(key: String, value: TuyaJSON)], api: TuyaActivationAPIConfig) async throws -> TuyaActivationResult
    func activationSaveMeta(devId: String, api: TuyaActivationAPIConfig) async throws
    func activationDeviceKeys(devId: String, api: TuyaActivationAPIConfig) async throws -> TuyaActivationDeviceKeys
    /// Drops the device from the home (`remove` call). `resetFactory` true also has the cloud wipe the
    /// device's data, as Smart Life's "Disconnect and wipe data" does (SDK `resetFactory`); false is its
    /// plain "Disconnect" (SDK `removeDevice`). Same call, only that field differs.
    func activationRemove(devId: String, api: TuyaActivationAPIConfig, resetFactory: Bool) async throws
    /// The key (`resetKey`) and IV (`random`) of the release frame.
    func activationResetKey(uuid: String, mac: String, encryptedValue: String,
                            api: TuyaActivationAPIConfig) async throws -> (key: String, iv: String)
    /// Whether the cloud holds a binding for the device; nil when the call is not configured.
    func activationBindStatus(uuid: String, mac: String, encryptValue: String,
                              api: TuyaActivationAPIConfig) async throws -> Bool?
}

extension TuyaActivationService {
    /// The activation rollback's removal: no factory reset.
    public func activationRemove(devId: String, api: TuyaActivationAPIConfig) async throws {
        try await activationRemove(devId: devId, api: api, resetFactory: false)
    }
}

extension TuyaCloudClient: TuyaActivationService {
    // Field names of the requests and answers (protocol definition).
    static let gidParam = "gid"
    static let zoneKey = "timeZone"
    static let tokenKey = "token"
    static let uuidKey = "uuid"
    static let macKey = "mac"
    static let encryptedAuthKeyKey = "encryptedAuthKey"
    static let randomKey = "random"
    static let resetKeyKey = "resetKey"
    /// The reset-key call names its field `encryptedValue`; the bind-status call names it `encryptValue`.
    static let encryptedValueKey = "encryptedValue"
    static let encryptValueKey = "encryptValue"
    static let devIdKey = "devId"
    static let metasKey = "metas"
    static let resetFactoryKey = "resetFactory"
    static let localKeyKey = "localKey"
    static let secKeyKey = "secKey"
    static let resultCodeKey = "resultCode"
    static let relyCloudKey = "relyCloud"
    static let errorCodeKey = "errorCode"
    static let groupIdKey = "groupId"
    static let homeNameKey = "name"
    /// Answer fields the device is later sent, copied verbatim.
    static let passThroughKeys = ["schema", "schemaId", "capability", "resetFactory", "stdTimeZone", "timeZone", "dstIntervals"]

    public func activationHomes() async throws -> [TuyaActivationHome] {
        let locations = try await deviceCall(TuyaCall("tuya.m.location.list", version: config.apiVersion))
        guard let homes = locations.arrayValue else { throw TuyaCloudError.badResponse() }
        return homes.compactMap { home in
            guard let object = home.objectValue, let id = object[Self.groupIdKey], id.isTruthy,
                  let text = id.pythonString else { return nil }
            return TuyaActivationHome(id: text, name: object[Self.homeNameKey]?.stringValue ?? text)
        }
    }

    public func activationToken(homeId: String, timeZone: String, api: TuyaActivationAPIConfig) async throws -> String {
        try api.validate()
        let result = try await deviceCall(TuyaCall(
            api.tokenAction, version: api.tokenVersion, payload: [Self.zoneKey: .string(timeZone)],
            extraParams: [(Self.gidParam, .string(homeId))]))
        guard let token = result.objectValue?[Self.tokenKey]?.stringValue, !token.isEmpty else {
            throw TuyaCloudError.badResponse()
        }
        return token
    }

    public func activationAuthKey(uuid: String, api: TuyaActivationAPIConfig) async throws -> (key: String, iv: String) {
        try api.validate()
        let result = try await deviceCall(TuyaCall(
            api.authKeyAction, version: api.authKeyVersion,
            payload: [Self.uuidKey: .string(uuid), Self.macKey: .string("")]))
        guard let object = result.objectValue else { throw TuyaCloudError.badResponse() }
        try Self.checkErrorCode(object)
        guard let key = object[Self.encryptedAuthKeyKey]?.stringValue, !key.isEmpty,
              let iv = object[Self.randomKey]?.stringValue, !iv.isEmpty else { throw TuyaCloudError.badResponse() }
        return (key, iv)
    }

    public func activationActivate(fields: [(key: String, value: TuyaJSON)],
                                   api: TuyaActivationAPIConfig) async throws -> TuyaActivationResult {
        try api.validate()
        let body = TuyaJSON.object(TuyaJSONObject(fields.map { ($0.key, $0.value) }))
        let result = try await deviceCall(TuyaCall(api.activateAction, version: api.activateVersion, payload: body))
        guard let object = result.objectValue else { throw TuyaCloudError.badResponse() }
        var extra: [String: String] = [:]
        for key in Self.passThroughKeys {
            if let value = object[key], !value.isNull { extra[key] = value.compactString() }
        }
        return TuyaActivationResult(
            devId: object[Self.devIdKey]?.stringValue ?? "",
            localKey: object[Self.localKeyKey]?.stringValue ?? "",
            secKey: object[Self.secKeyKey]?.stringValue ?? "",
            resultCode: object[Self.resultCodeKey]?.stringValue ?? "",
            relyCloud: object[Self.relyCloudKey]?.isTruthy ?? false,
            errorCode: object[Self.errorCodeKey].flatMap { $0.isTruthy ? $0.pythonString : nil },
            fields: extra)
    }

    public func activationSaveMeta(devId: String, api: TuyaActivationAPIConfig) async throws {
        try api.validate()
        let metas = TuyaJSON.object(TuyaJSONObject([(api.metaKey, .string(api.metaValue))])).compactString()
        let result = try await deviceCall(TuyaCall(
            api.metaAction, version: api.metaVersion,
            payload: [Self.devIdKey: .string(devId), Self.metasKey: .string(metas)]))
        if result == .bool(false) { throw TuyaCloudError(code: "META_SAVE_FAILED") }
    }

    public func activationDeviceKeys(devId: String, api: TuyaActivationAPIConfig) async throws -> TuyaActivationDeviceKeys {
        try api.validate()
        let result = try await deviceCall(TuyaCall(
            api.deviceAction, version: api.deviceVersion, payload: [Self.devIdKey: .string(devId)]))
        guard let object = result.objectValue, let localKey = object[Self.localKeyKey]?.stringValue,
              !localKey.isEmpty else { throw TuyaCloudError.badResponse() }
        return TuyaActivationDeviceKeys(localKey: localKey, secKey: object[Self.secKeyKey]?.stringValue)
    }

    public func activationRemove(devId: String, api: TuyaActivationAPIConfig, resetFactory: Bool) async throws {
        try api.validate()
        let result = try await deviceCall(TuyaCall(
            api.removeAction, version: api.removeVersion,
            payload: [Self.devIdKey: .string(devId), Self.resetFactoryKey: .bool(resetFactory)]))
        if result == .bool(false) { throw TuyaCloudError(code: "REMOVE_FAILED") }
    }

    public func activationResetKey(uuid: String, mac: String, encryptedValue: String,
                                   api: TuyaActivationAPIConfig) async throws -> (key: String, iv: String) {
        let call = try api.resetKeyCall()
        let result = try await deviceCall(TuyaCall(
            call.action, version: call.version,
            payload: [Self.uuidKey: .string(uuid), Self.macKey: .string(mac), Self.encryptedValueKey: .string(encryptedValue)]))
        guard let object = result.objectValue else { throw TuyaCloudError.badResponse() }
        try Self.checkErrorCode(object)
        guard let key = object[Self.resetKeyKey]?.stringValue, !key.isEmpty,
              let iv = object[Self.randomKey]?.stringValue, !iv.isEmpty else { throw TuyaCloudError.badResponse() }
        return (key, iv)
    }

    public func activationBindStatus(uuid: String, mac: String, encryptValue: String,
                                     api: TuyaActivationAPIConfig) async throws -> Bool? {
        guard let call = try api.bindStatusCall() else { return nil }
        let result = try await deviceCall(TuyaCall(
            call.action, version: call.version,
            payload: [Self.uuidKey: .string(uuid), Self.macKey: .string(mac), Self.encryptValueKey: .string(encryptValue)]))
        guard case .bool(let bound) = result else { throw TuyaCloudError.badResponse() }
        return bound
    }

    /// An answer can carry its own failure inside a successful reply.
    private static func checkErrorCode(_ object: TuyaJSONObject) throws {
        if let code = object[errorCodeKey], code.isTruthy, let text = code.pythonString {
            throw TuyaCloudError(code: text, number: TuyaErrorNumber.cloud)
        }
    }
}
