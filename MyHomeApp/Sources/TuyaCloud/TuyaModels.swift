import Foundation

/// One device in the tinytuya devices.json roster shape (identity fields).
public struct TuyaDevice: Sendable, Codable, Hashable {
    public let name: String
    public let id: String
    /// Local key; a secret, never log it.
    public let key: String
    public let mac: String
    public let uuid: String
    public let category: String
    public let productId: String
    public let sub: Bool
    public let icon: String

    public init(name: String, id: String, key: String, mac: String, uuid: String,
                category: String, productId: String, sub: Bool, icon: String) {
        self.name = name
        self.id = id
        self.key = key
        self.mac = mac
        self.uuid = uuid
        self.category = category
        self.productId = productId
        self.sub = sub
        self.icon = icon
    }

    private enum CodingKeys: String, CodingKey {
        case name, id, key, mac, uuid, category, sub, icon
        case productId = "product_id"
    }

    /// One app device -> roster entry; nil when it has no device id.
    static func map(_ raw: TuyaJSONObject) -> TuyaDevice? {
        guard let id = raw["devId"]?.stringValue, !id.isEmpty else { return nil }
        var mac = ""
        if let text = raw["mac"]?.stringValue, text.count == 12 {
            let characters = Array(text)
            mac = stride(from: 0, to: 12, by: 2)
                .map { String(characters[$0..<$0 + 2]) }
                .joined(separator: ":")
        }
        let name = raw["name"]?.stringValue
        return TuyaDevice(
            name: (name?.isEmpty == false ? name : nil) ?? id,
            id: id,
            key: raw["localKey"]?.stringValue ?? "",
            mac: mac,
            uuid: raw["uuid"]?.stringValue ?? "",
            category: raw["category"]?.stringValue ?? "",
            productId: raw["productId"]?.stringValue ?? "",
            sub: raw["virtual"]?.isTruthy ?? false,
            icon: raw["iconUrl"]?.stringValue ?? "")
    }
}

/// Newest logged change of one dp from the cloud dp history.
public struct TuyaDPChange: Sendable, Equatable, Encodable {
    public let dpId: String
    /// Nil when no usable event is in the lookback window.
    public let value: Bool?
    /// Epoch seconds of that event.
    public let at: Int?

    private enum CodingKeys: String, CodingKey { case dpId, value, at }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(dpId, forKey: .dpId)
        try container.encode(value, forKey: .value)
        try container.encode(at, forKey: .at)
    }
}

/// One room of the account's homes, from the room list call.
public struct TuyaRoom: Sendable, Hashable, Identifiable {
    public let id: Int
    public let name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}
