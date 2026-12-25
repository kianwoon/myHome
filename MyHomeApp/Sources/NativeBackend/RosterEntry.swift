import Foundation
import HomeReach
import TuyaCloud
import TuyaLocal

/// One devices.json record. The whole object is kept (ordered, every field),
/// so fields this module does not know survive a read-modify-write; the
/// accessors only read the few fields the exchange layer needs. The record
/// holds the local key, so its description, debug description and mirror show
/// the id and field names only, never a value.
public struct RosterEntry: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public let raw: TuyaJSONObject

    public var description: String { "RosterEntry(id: \(id ?? "-"), fields: \(raw.keys.joined(separator: ",")))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror {
        Mirror(self, children: ["id": id ?? "-", "fields": raw.keys], displayStyle: .struct)
    }

    public init(_ raw: TuyaJSONObject) {
        self.raw = raw
    }

    public var id: String? { raw["id"]?.stringValue }

    /// The data point of a fan light's own fan switch, its power; nil for every other device, whose
    /// power is the usual data point.
    var fanPowerDpId: String? {
        raw["spec"]?.objectValue?.members.first {
            $0.value.objectValue?["code"]?.stringValue.map(LitTuyaCodes.fanPower.contains) ?? false
        }?.key
    }

    /// The Tuya account listed this device at the last sync.
    public var isCloudListed: Bool { raw["cloud"]?.boolValue == true }

    /// The LAN address; an empty string counts as none, as Python truthiness does.
    public var ip: String? {
        guard let text = raw["ip"]?.stringValue, !text.isEmpty else { return nil }
        return text
    }

    /// The local key; empty counts as none.
    public var key: String? {
        guard let text = raw["key"]?.stringValue, !text.isEmpty else { return nil }
        return text
    }

    public var mac: String? {
        guard let text = raw["mac"]?.stringValue, !text.isEmpty else { return nil }
        return text
    }

    /// The stored protocol version as text: "3.5", or a number written as 3.5.
    public var versionText: String? {
        switch raw["version"] {
        case .string(let text)?: return text
        case .double(let number)?: return String(number)
        case .int(let number)?: return String(number)
        default: return nil
        }
    }

    /// The version when it is one this port speaks (3.4 / 3.5), else nil.
    public var localVersion: TuyaLocalVersion? {
        versionText.flatMap { TuyaLocalVersion(string: $0) }
    }

    /// A copy with fields set; an existing key keeps its position.
    public func setting(_ fields: [String: TuyaJSON]) -> RosterEntry {
        var object = raw
        for name in fields.keys.sorted() { object[name] = fields[name] }
        return RosterEntry(object)
    }
}
