import Foundation

// Wi-Fi list scan over Bluetooth (SDK FetchWiFiListInstruction): the app sends code 0x801E and the
// device answers with a 0x801F notification, subcode 3, carrying `{"wifi_list":[...]}`. Pure.
// SSIDs are shown on screen only: nothing here logs them.

/// One network the device heard. `rssi` is nil when the entry has no signal field.
public struct TuyaBLEWifiNetwork: Sendable, Equatable {
    public let ssid: String
    public let rssi: Int?

    public init(ssid: String, rssi: Int?) {
        self.ssid = ssid
        self.rssi = rssi
    }
}

enum TuyaBLEWifiScan {
    /// Data-block prefix of the request (the SDK's `[00 00 00 03]`).
    static let requestHeader: [UInt8] = [0x00, 0x00, 0x00, 0x03]
    /// The notification's subcode for the Wi-Fi list (progress is 4). Bytes 2..3 of the payload, big-endian.
    static let listSubcode: UInt16 = 3
    /// Bytes in front of the JSON in a 0x801F payload: flags (2) + subcode (2).
    static let notificationHeaderSize = 4
    static let countKey = "cnt"
    static let listKey = "wifi_list"
    static let ssidKey = "ssid"
    /// Entry keys that carry the signal strength, in order of preference.
    static let signalKeys = ["rssi", "signal"]

    /// Code 0x801E payload: `[00 00 00 03]{"cnt":N}`. `count` must be positive.
    static func requestPayload(count: Int) throws -> [UInt8] {
        guard count > 0 else { throw TuyaBLEError.invalidValue(countKey) }
        return requestHeader + Array("{\"\(countKey)\":\(count)}".utf8)
    }

    /// The subcode of a 0x801F payload: bytes 2..3 when there are four or more bytes, else the first byte.
    static func subcode(_ payload: [UInt8]) -> UInt16? {
        if payload.count >= notificationHeaderSize { return UInt16(payload[2]) << 8 | UInt16(payload[3]) }
        return payload.first.map(UInt16.init)
    }

    /// The JSON object after the 0x801F header; nil when it is not one. Like the SDK, every backslash
    /// is doubled first (a device may send them unescaped), and a trailing NUL is dropped.
    private static func object(_ bytes: [UInt8]) -> [String: Any]? {
        var text = bytes
        while text.last == 0 { text.removeLast() }
        let doubled = String(decoding: text, as: UTF8.self).replacingOccurrences(of: "\\", with: "\\\\")
        return (try? JSONSerialization.jsonObject(with: Data(doubled.utf8))) as? [String: Any]
    }

    private static func entries(_ payloadAfterHeader: [UInt8]) -> [[String: Any]]? {
        guard let list = object(payloadAfterHeader)?[listKey] as? [Any] else { return nil }
        return list.compactMap { $0 as? [String: Any] }
    }

    /// Parses `{"wifi_list":[{...}]}`. An entry without a non-empty string `ssid` is skipped; the
    /// signal is the first Int found under `signalKeys`. Nil when the bytes are not that object.
    static func parseList(_ payloadAfterHeader: [UInt8]) -> [TuyaBLEWifiNetwork]? {
        guard let entries = entries(payloadAfterHeader) else { return nil }
        return entries.compactMap { entry in
            guard let ssid = entry[ssidKey] as? String, !ssid.isEmpty else { return nil }
            let rssi = signalKeys.lazy.compactMap { entry[$0] as? Int }.first
            return TuyaBLEWifiNetwork(ssid: ssid, rssi: rssi)
        }
    }

    /// The entry key names other than the ssid and signal fields (names only, never values), sorted,
    /// for the log: the real field set of a device is not confirmed.
    static func otherEntryKeys(_ payloadAfterHeader: [UInt8]) -> [String] {
        let known = Set([ssidKey] + signalKeys)
        let keys = (entries(payloadAfterHeader) ?? []).flatMap { $0.keys }
        return Array(Set(keys).subtracting(known)).sorted()
    }

    /// Top-level key names of a JSON payload (names only, never values); nil when it holds none.
    static func topLevelKeys(_ payloadAfterHeader: [UInt8]) -> [String]? {
        object(payloadAfterHeader).map { $0.keys.sorted() }
    }
}
