// Command ids, request payloads and reply parsers of the Briturn add-device protocol
// (docs/briturn-add-device.md section 5). Replies the doc does not fully specify are parsed
// tolerantly and the raw shape is reported, so a live light shows what it really sends.

import Foundation

public enum BriturnCommand {
    public static let wifiList: UInt8 = 1
    public static let disconnectWifi: UInt8 = 2
    public static let wifiState: UInt8 = 3
    public static let setRouter: UInt8 = 4
    public static let setServer: UInt8 = 5
    public static let netState: UInt8 = 7
    public static let reset: UInt8 = 8
    public static let netType: UInt8 = 9
    /// The net-type command of "protocol 2" chips: a raw byte, no reply.
    public static let netTypeProtocol2: UInt8 = 28
    public static let extendedAttributes: UInt8 = 30
    public static let supportedCommands: UInt8 = 31
}

public enum BriturnProvisionPayload {
    /// `""` as UTF-8: the request payload of cmd 1, 3 and 7 (bytes 22 22).
    public static let emptyJSONString: [UInt8] = [0x22, 0x22]
    /// `netType` value that marks "Bluetooth local" (doc section 6; the meaning is inferred).
    public static let netTypeBluetoothLocal = 2

    static func json(_ object: [String: Any]) -> [UInt8] {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return [UInt8](data)
    }

    /// cmd 4 body. The BSSID goes without ':' and only when known.
    public static func setRouter(ssid: String, password: String, bssid: String?) -> [UInt8] {
        var body: [String: Any] = ["ssid": ssid, "password": password]
        if let bssid, !bssid.isEmpty { body["bssid"] = bssid.replacingOccurrences(of: ":", with: "") }
        return json(body)
    }

    /// cmd 5 body. `app` is sent only when configured. Briturn's app (`BleBindHelp` configRemote,
    /// 0x26c50ac) sends it as a number (34 with a uuid, 32 without), so a numeric value goes as one.
    public static func setServer(ip: String, port: Int, uuid: String, app: String?) -> [UInt8] {
        var body: [String: Any] = ["ip": ip, "port": port, "uuid": uuid]
        if let app, !app.isEmpty { body["app"] = Int(app).map { $0 as Any } ?? app }
        return json(body)
    }

    /// cmd 9 body.
    public static func netType() -> [UInt8] { json(["netType": netTypeBluetoothLocal]) }

    /// cmd 28 body: one raw byte.
    public static func netTypeProtocol2() -> [UInt8] { [UInt8(netTypeBluetoothLocal)] }
}

/// One network from cmd 1.
public struct BriturnWifiNetwork: Equatable, Sendable {
    public let ssid: String
    public let bssid: String?
    /// The `r` value when numeric: believed to be a signal reading, unconfirmed.
    public let rssi: Int?
    /// The `a` value when numeric: meaning unknown.
    public let a: Int?
}

/// The fields of cmd 7 worth showing or sending to the cloud. Mesh keys (mskey, mspwd, msltk) are
/// never read into this type.
public struct BriturnNetState: Equatable, Sendable {
    public let code: Int?
    public let mac: String?
    public let moduleID: String?
    public let lver: Int?
    public let lverText: String?
    public let secondsSincePowerOn: Int?
    public let aesVer: Int?
    public let iconFlag: Int?
    public let lanCode: Int?
    public let wanCode: Int?
    public let uuid: String?
    /// Every key the reply carried (names only).
    public let keys: [String]
    /// Values as the light gave them (native JSON types), for the cloud add body.
    let passthrough: [String: PassthroughValue]

    /// Reply key -> cloud add-body key for the values that may go to the cloud (non-secret).
    /// Verified 2026-12-14 against the account's existing records of the same light: the cloud keeps
    /// cmd 7's `lver` text as `firmwareVer` and its `MID` as `moduleID`. `securityId` is cmd 7's
    /// `MACID` (Briturn app `BleBindHelp.loopCloud`; the cloud answers 400 "securityId must not be
    /// blank" without it). Values are never logged, only key names.
    static let forwardedKeys: [(reply: String, cloud: String)] = [
        ("MID", "moduleId"), ("lver", "firmwareVer"), ("MACID", "securityId"), ("aesVer", "aesVer"),
        ("iconFlage", "iconFlag")]
    /// A value the light sends for "none" (live: `iconFlage` "-"); never forwarded.
    static let absentMarker = "-"
    /// `lver` is `<productId hex>_<build>_<date>_<module>`; the cloud's productId is that first part.
    static let lverSeparator: Character = "_"
    static let lverProductRadix = 16

    /// The productId the light itself reports (the hex prefix of `lver`), nil when absent.
    public var lverProductID: Int? {
        guard let text = lverText, let head = text.split(separator: Self.lverSeparator).first else { return nil }
        return Int(head, radix: Self.lverProductRadix)
    }

    public var isSuccess: Bool { code == 0 }

    /// A cloud-body fragment: the light's own values under the cloud's key names.
    public func cloudFields() -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in passthrough where value != .string(Self.absentMarker) { out[key] = value.any }
        return out
    }
}

/// A JSON scalar kept with its native type (Sendable, unlike `Any`).
enum PassthroughValue: Equatable, Sendable {
    case string(String), int(Int), double(Double), bool(Bool)
    var any: Any {
        switch self {
        case .string(let value): return value
        case .int(let value): return value
        case .double(let value): return value
        case .bool(let value): return value
        }
    }
}

public enum BriturnReplyParser {
    static func object(_ bytes: [UInt8]) -> [String: Any]? {
        guard bytes.first == 0x7B else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(bytes))) as? [String: Any]
    }

    static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }

    /// `{"code":..,"payload":{..}}`: the inner object (or the root when there is no `payload`).
    static func inner(_ root: [String: Any]) -> [String: Any] { (root["payload"] as? [String: Any]) ?? root }

    /// The reply's `code`; nil when the reply is not JSON or has none.
    public static func code(_ bytes: [UInt8]) -> Int? { object(bytes).flatMap { integer($0["code"]) } }

    public static func netState(_ bytes: [UInt8]) -> BriturnNetState? {
        guard let root = object(bytes) else { return nil }
        let body = inner(root)
        func text(_ key: String) -> String? { (body[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        var passthrough: [String: PassthroughValue] = [:]
        for (replyKey, cloudKey) in BriturnNetState.forwardedKeys {
            guard let value = body[replyKey] else { continue }
            if let string = value as? String { passthrough[cloudKey] = .string(string) }
            else if let number = value as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() { passthrough[cloudKey] = .bool(number.boolValue) }
                else if number.doubleValue == Double(number.intValue) { passthrough[cloudKey] = .int(number.intValue) }
                else { passthrough[cloudKey] = .double(number.doubleValue) }
            }
        }
        return BriturnNetState(
            code: integer(root["code"]), mac: text("MAC"), moduleID: text("MID"),
            lver: integer(body["lver"]), lverText: body["lver"] as? String, secondsSincePowerOn: integer(body["time"]),
            aesVer: integer(body["aesVer"]), iconFlag: integer(body["iconFlage"]),
            lanCode: integer(body["LANcode"]), wanCode: integer(body["WANcode"]), uuid: text("uuid"),
            keys: body.keys.sorted(), passthrough: passthrough)
    }

    /// cmd 3: `payload.state`.
    public static func wifiState(_ bytes: [UInt8]) -> Int? {
        guard let root = object(bytes) else { return nil }
        return integer(inner(root)["state"])
    }

    /// cmd 1: a list of maps with keys a, r, b, s (s = SSID, b = BSSID). The list may sit at the
    /// payload, or under the first array value of the payload object.
    public static func wifiList(_ bytes: [UInt8]) -> [BriturnWifiNetwork]? {
        var list: [[String: Any]]?
        if bytes.first == 0x5B {
            list = (try? JSONSerialization.jsonObject(with: Data(bytes))) as? [[String: Any]]
        } else if let root = object(bytes) {
            if let array = root["payload"] as? [[String: Any]] { list = array }
            else if let body = root["payload"] as? [String: Any] {
                list = body.sorted { $0.key < $1.key }.compactMap { $0.value as? [[String: Any]] }.first
            } else {
                list = root.sorted { $0.key < $1.key }.compactMap { $0.value as? [[String: Any]] }.first
            }
        }
        guard let list else { return nil }
        return list.compactMap { item in
            guard let ssid = item["s"] as? String, !ssid.isEmpty else { return nil }
            return BriturnWifiNetwork(ssid: ssid, bssid: item["b"] as? String, rssi: integer(item["r"]), a: integer(item["a"]))
        }
    }

    /// cmd 31: the command ids the light supports. JSON (an array, or an object holding one; items
    /// numbers or hex strings) or, otherwise, one id per byte. The wire shape is unconfirmed.
    public static func supportedCommands(_ bytes: [UInt8]) -> [Int] {
        func ids(_ items: [Any]) -> [Int] {
            items.compactMap { item in
                if let text = item as? String { return Int(text, radix: 16) }
                return integer(item)
            }
        }
        if bytes.first == 0x5B, let array = (try? JSONSerialization.jsonObject(with: Data(bytes))) as? [Any] {
            return ids(array)
        }
        if let root = object(bytes) {
            let body = inner(root)
            if let array = body.sorted(by: { $0.key < $1.key }).compactMap({ $0.value as? [Any] }).first { return ids(array) }
            if let array = root["payload"] as? [Any] { return ids(array) }
            return []
        }
        return bytes.map { Int($0) }
    }

    /// Whether the supported list offers a Bluetooth-only net type (cmd 9 or 28).
    public static func supportsBluetoothOnly(_ supported: [Int]) -> Bool {
        supported.contains(Int(BriturnCommand.netType)) || supported.contains(Int(BriturnCommand.netTypeProtocol2))
    }

    /// cmd 30: TLV, 2-byte type and 2-byte length (big-endian assumed), then data.
    public static func extendedAttributes(_ bytes: [UInt8]) -> [(type: Int, value: [UInt8])] {
        var out: [(type: Int, value: [UInt8])] = []
        var offset = 0
        while offset + 4 <= bytes.count {
            let type = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            guard offset + 4 + length <= bytes.count else { break }
            out.append((type, Array(bytes[(offset + 4)..<(offset + 4 + length)])))
            offset += 4 + length
        }
        return out
    }
}
