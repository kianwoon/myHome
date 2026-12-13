import Foundation

// Wi-Fi enable over Bluetooth for an already-bound device (docs/tuya-ble-activation.md section 11):
// what the DEVICE_INFO tail says about the device, and the two payload encodings (PSK: code 0x801B,
// otherwise code 28). Pure. The Wi-Fi name, password and cloud `env`/`reg` are secrets: nothing
// here logs, prints or stores them.

/// What the Wi-Fi send needs from the DEVICE_INFO reply. Parsing never fails: a field the device
/// did not send (or a payload too short to hold it) is simply nil / false.
public struct TuyaBLEWifiCapabilities: Equatable, Sendable {
    /// Capability bit 8 (`slFlag`): the device takes the PSK variant (code 0x801B, channel 1007).
    public let securityFlag: Bool
    /// The device's securityLevel; only present when `securityFlag` is set.
    public let securityLevel: Int?
    /// Largest data block the device takes in one frame.
    public let packetMaxSize: Int?
    /// combosFlag bit 0: the device can scan for nearby Wi-Fi networks (code 0x801E). False when the
    /// flag is absent or the tail is too short to hold it.
    public let scanSupported: Bool

    /// Bit index of the security flag in the 3-byte big-endian capability value.
    static let securityFlagBit = 8
    /// Bit index of the Wi-Fi list scan support in combosFlag.
    static let scanSupportedBit = 0
    /// Positions in the length-prefixed tail (from `TuyaBLEDeviceInfo.variableTailStart`):
    /// fwKey, zigbeeMac, OTA list, packetMaxSize, then securityLevel when the flag is set, then combosFlag.
    static let packetMaxSizeField = 3
    static let securityLevelField = 4

    init(securityFlag: Bool, securityLevel: Int?, packetMaxSize: Int?, scanSupported: Bool = false) {
        self.securityFlag = securityFlag
        self.securityLevel = securityLevel
        self.packetMaxSize = packetMaxSize
        self.scanSupported = scanSupported
    }

    /// Reads the capability bytes and the tail of a DEVICE_INFO payload.
    init(payload: [UInt8]) {
        let range = TuyaBLEDeviceInfo.capabilityRange
        guard payload.count >= range.upperBound else {
            self.init(securityFlag: false, securityLevel: nil, packetMaxSize: nil)
            return
        }
        let capability = payload[range].reduce(0) { $0 << 8 | Int($1) }
        let flag = (capability >> Self.securityFlagBit) & 1 == 1
        var fields: [[UInt8]?] = []
        var index = TuyaBLEDeviceInfo.variableTailStart
        let combosField = (flag ? Self.securityLevelField : Self.packetMaxSizeField) + 1
        let wanted = combosField
        while index < payload.count, fields.count <= wanted {
            let end = index + 1 + Int(payload[index])
            // A field cut short by the end of the payload is unknown, and so is everything after it.
            guard end <= payload.count else { break }
            fields.append(Array(payload[(index + 1)..<end]))
            index = end
        }
        func number(_ field: Int) -> Int? {
            guard field < fields.count, let bytes = fields[field], !bytes.isEmpty,
                  bytes.count <= MemoryLayout<UInt32>.size else { return nil }
            return bytes.reduce(0) { $0 << 8 | Int($1) }
        }
        let combos = number(combosField) ?? 0
        self.init(securityFlag: flag, securityLevel: flag ? number(Self.securityLevelField) : nil,
                  packetMaxSize: number(Self.packetMaxSizeField),
                  scanSupported: (combos >> Self.scanSupportedBit) & 1 == 1)
    }
}

/// The Wi-Fi network to join, as the cloud-side fields the device expects. A secret: it prints and
/// dumps as redacted, like the keys.
public struct TuyaBLEWifiRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let ssid: String
    public let password: String
    /// `secket` from the cloud's env call.
    public let env: String
    public let region: String

    public init(ssid: String, password: String, env: String, region: String) {
        self.ssid = ssid
        self.password = password
        self.env = env
        self.region = region
    }

    public var description: String { "TuyaBLEWifiRequest(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [Mirror.Child](), displayStyle: .struct) }
}

/// Fetches the cloud's security config (as JSON object text) for the securityLevel the device
/// reported. Called by the session once it knows the device takes the PSK variant.
public typealias TuyaBLEWifiRegProvider = @Sendable (_ securityLevel: Int) async throws -> String

/// The device's 0x801F progress notification (subcode 4): three integers, no secrets.
public struct TuyaBLEWifiProgress: Equatable, Sendable {
    public let type: Int
    public let stage: Int
    public let status: Int
    /// The device's own bytes in front of the JSON (subcode and any flags): their width is not
    /// pinned down by the spec, so they are kept for the log. Device-originated, not secret.
    public let header: [UInt8]

    private static let objectStart = UInt8(ascii: "{")

    init(type: Int, stage: Int, status: Int, header: [UInt8] = []) {
        self.type = type
        self.stage = stage
        self.status = status
        self.header = header
    }

    /// Parses `[header...][JSON]`. The JSON is found by its opening brace (the header width is a
    /// guess: `04`, or `00 04`, or flags first); nil when there is none or a number is missing.
    static func parse(_ payload: [UInt8]) -> TuyaBLEWifiProgress? {
        guard let start = payload.firstIndex(of: objectStart),
              let object = (try? JSONSerialization.jsonObject(with: Data(payload[start...]))) as? [String: Any],
              let type = object["type"] as? Int, let stage = object["stage"] as? Int,
              let status = object["status"] as? Int else { return nil }
        return TuyaBLEWifiProgress(type: type, stage: stage, status: status, header: Array(payload[..<start]))
    }
}

enum TuyaBLEWifiPayload {
    /// Sub-command in front of the JSON on the app-to-device data channel (1007; 1006 is 00 01).
    static let pskSubcommand: [UInt8] = [0x00, 0x02]
    /// The flag pair in front of an unfragmented 0x801B frame.
    static let unfragmentedFlags: [UInt8] = [0x00, 0x00]

    /// `{"ssid","pwd","env","region"[,"reg"]}` in that fixed order, UTF-8. `reg` is the cloud's
    /// security config as JSON object text; it is re-encoded with sorted keys so the bytes are
    /// stable, and must be an object.
    static func json(_ request: TuyaBLEWifiRequest, reg: String?) throws -> [UInt8] {
        var members = try [("ssid", request.ssid), ("pwd", request.password), ("env", request.env),
                           ("region", request.region)].map { "\(try quoted($0.0)):\(try quoted($0.1))" }
        if let reg {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(reg.utf8))) as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: object,
                                                         options: [.sortedKeys, .withoutEscapingSlashes]) else {
                throw TuyaBLEError.invalidValue("reg")
            }
            members.append("\(try quoted("reg")):" + String(decoding: data, as: UTF8.self))
        }
        return Array(("{" + members.joined(separator: ",") + "}").utf8)
    }

    /// Code 0x801B payload: `[00 00][00 02][json]`. The data block (sub-command + JSON) must fit
    /// `packetMaxSize`; larger needs sub-packeting, which is not implemented, so it throws.
    static func pskPayload(json: [UInt8], packetMaxSize: Int?) throws -> [UInt8] {
        guard let limit = packetMaxSize else { throw TuyaBLEError.invalidValue("packetMaxSize") }
        let data = pskSubcommand + json
        guard data.count <= limit else { throw TuyaBLEError.payloadTooLarge(size: data.count, limit: limit) }
        return unfragmentedFlags + data
    }

    /// Code 28 payload: the JSON and a trailing NUL, as the SDK sends it.
    static func legacyPayload(json: [UInt8]) -> [UInt8] { json + [0] }

    private static func quoted(_ text: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: text,
                                              options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}
