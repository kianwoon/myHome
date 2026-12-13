// The cloud calls of adding a new Briturn light (docs/briturn-add-device.md section 7). Body fields
// the doc marks unconfirmed are sent only when the caller has a value for them; nothing is invented.

import Foundation

public enum BriturnAddEndpoint {
    public static let bindState = "/app/device/bind/state"
    public static let wifiServer = "/app/device/wifi/server"
    public static let wifiAdd = "/app/device/wifi/add"
    public static let bleAdd = "/app/device/ble/add"
    public static let homeList = "/app/home/list"
    public static let deviceList = "/app/device/list"
    /// Cloud entity type of a Wi-Fi light and of a Bluetooth-only one.
    public static let wifiEntityType = "TCP_WF"
    public static let bluetoothEntityType = "BLE"
    /// `encryptType` of the Bluetooth-only add: by the light's manufacturer id (doc section 6).
    public static let encryptTypeWifiBle = "TYPE_1"
    public static let encryptTypeBleOnly = "TYPE_2"
}

/// `/app/device/bind/state`: "already bound" as a bool in the doc; other shapes are reported.
public enum BriturnBindState: Equatable, Sendable {
    case bound, unbound
    /// The reply's `data` was neither a bool nor a number; carries its shape (type, key names).
    case unknown(shape: String)
}

/// The values of the `server` / `serverOld` keys of `/app/device/wifi/server` ("ip,port").
public struct BriturnAddServers: Equatable, Sendable {
    public let values: [String: String]
    public init(values: [String: String]) { self.values = values }
}

/// What a bind call answered; key names only, never the body.
public struct BriturnAddResult: Equatable, Sendable {
    public let online: Bool?
    public let deviceID: Int?
    public let keys: [String]

    public init(online: Bool?, deviceID: Int?, keys: [String]) {
        self.online = online
        self.deviceID = deviceID
        self.keys = keys
    }
}

/// The light's identity for the add bodies. `extra` holds the optional fields (moduleId, version,
/// aesVer, iconFlag, firmwareVer, ...) under their cloud names, with the light's own value types.
public struct BriturnAddFields: @unchecked Sendable {
    public var homeID: Int
    public var name: String
    public var mac: String
    public var productID: Int
    public var uuid: String?
    public var extra: [String: Any]

    public init(homeID: Int, name: String, mac: String, productID: Int, uuid: String?, extra: [String: Any] = [:]) {
        self.homeID = homeID
        self.name = name
        self.mac = mac
        self.productID = productID
        self.uuid = uuid
        self.extra = extra
    }
}

public protocol BriturnAddCloud: Sendable {
    func firstHomeID() async throws -> Int
    func bindState(entityType: String, uuid: String?, mac: String) async throws -> BriturnBindState
    func wifiServers() async throws -> BriturnAddServers
    func addWifiLight(_ fields: BriturnAddFields) async throws -> BriturnAddResult
    func addBluetoothLight(_ fields: BriturnAddFields, encryptType: String) async throws -> BriturnAddResult
    /// `version` of a light already in the home with the same product and module (the light's own
    /// replies carry no such number); nil when there is none or the read fails.
    func referenceVersion(homeID: Int, productID: Int, moduleID: String?) async -> Int?
}

public extension BriturnAddCloud {
    func referenceVersion(homeID: Int, productID: Int, moduleID: String?) async -> Int? { nil }
}

public enum BriturnAddBody {
    public static func bindState(entityType: String, uuid: String?, mac: String) -> [String: Any] {
        var body: [String: Any] = ["entityType": entityType, "macAddress": mac]
        if let uuid, !uuid.isEmpty { body["uuid"] = uuid }
        return body
    }

    static func common(_ fields: BriturnAddFields, entityType: String) -> [String: Any] {
        var body = fields.extra
        body["homeId"] = fields.homeID
        body["name"] = fields.name
        body["entityType"] = entityType
        body["macAddress"] = fields.mac
        body["productId"] = fields.productID
        if let uuid = fields.uuid, !uuid.isEmpty { body["uuid"] = uuid }
        return body
    }

    public static func wifiAdd(_ fields: BriturnAddFields) -> [String: Any] {
        common(fields, entityType: BriturnAddEndpoint.wifiEntityType)
    }

    public static func bleAdd(_ fields: BriturnAddFields, encryptType: String) -> [String: Any] {
        var body = common(fields, entityType: BriturnAddEndpoint.bluetoothEntityType)
        body["encryptType"] = encryptType
        return body
    }
}

extension BriturnCloudClient: BriturnAddCloud {
    /// One call under the session lock (never held across a poll).
    private func call(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        await acquireSessionOperation()
        defer { releaseSessionOperation() }
        return try await authenticatedPost(path: path, body: body)
    }

    public func firstHomeID() async throws -> Int {
        let response = try await call(BriturnAddEndpoint.homeList, [:])
        guard let homes = response["data"] as? [[String: Any]],
              let id = homes.lazy.compactMap({ BriturnCloudDevice.integer($0["homeId"]) }).first else {
            throw BriturnCloudError.invalidResponse
        }
        return id
    }

    public func bindState(entityType: String, uuid: String?, mac: String) async throws -> BriturnBindState {
        let response = try await call(BriturnAddEndpoint.bindState,
                                      BriturnAddBody.bindState(entityType: entityType, uuid: uuid, mac: mac))
        return Self.parseBindState(response["data"])
    }

    static func parseBindState(_ data: Any?) -> BriturnBindState {
        if let number = data as? NSNumber { return number.boolValue ? .bound : .unbound }
        if let object = data as? [String: Any] {
            if let flag = object.values.compactMap({ $0 as? NSNumber }).first { return flag.boolValue ? .bound : .unbound }
            return .unknown(shape: "object keys=\(object.keys.sorted().joined(separator: ","))")
        }
        return .unknown(shape: data == nil ? "missing" : String(describing: type(of: data!)))
    }

    public func wifiServers() async throws -> BriturnAddServers {
        let response = try await call(BriturnAddEndpoint.wifiServer, [:])
        guard let data = response["data"] as? [String: Any] else { throw BriturnCloudError.invalidResponse }
        return BriturnAddServers(values: data.compactMapValues { $0 as? String })
    }

    public func referenceVersion(homeID: Int, productID: Int, moduleID: String?) async -> Int? {
        guard let response = try? await call(BriturnAddEndpoint.deviceList, ["homeId": homeID]),
              let items = response["data"] as? [[String: Any]] else { return nil }
        return Self.referenceVersion(in: items, productID: productID, moduleID: moduleID)
    }

    static func referenceVersion(in items: [[String: Any]], productID: Int, moduleID: String?) -> Int? {
        items.lazy.compactMap { item -> Int? in
            guard BriturnCloudDevice.integer(item["productId"]) == productID else { return nil }
            let property = (item["entityData"] as? [String: Any])?["property"] as? [String: Any]
            if let moduleID, let theirs = property?["moduleID"] as? String, theirs != moduleID { return nil }
            return BriturnCloudDevice.integer(item["version"])
        }.first
    }

    public func addWifiLight(_ fields: BriturnAddFields) async throws -> BriturnAddResult {
        Self.parseAddResult(try await call(BriturnAddEndpoint.wifiAdd, BriturnAddBody.wifiAdd(fields)))
    }

    public func addBluetoothLight(_ fields: BriturnAddFields, encryptType: String) async throws -> BriturnAddResult {
        Self.parseAddResult(try await call(BriturnAddEndpoint.bleAdd, BriturnAddBody.bleAdd(fields, encryptType: encryptType)))
    }

    static func parseAddResult(_ response: [String: Any]) -> BriturnAddResult {
        let data = response["data"] as? [String: Any] ?? [:]
        let online = (data["online"] as? NSNumber).map { $0.boolValue }
        return BriturnAddResult(online: online, deviceID: BriturnCloudDevice.integer(data["deviceId"]),
                                keys: data.keys.sorted())
    }
}
