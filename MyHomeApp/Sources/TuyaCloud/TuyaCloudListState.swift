import Foundation

/// What the cloud's device list says about one device in one call: whether it is online, when it
/// last reported any data (`dpMaxTime`, milliseconds since 1970) and the values it kept from
/// that report. `lastReport` is not "offline since", and `dps` are only as current as that report.
public struct TuyaCloudListState: Sendable, Equatable {
    /// True when any module of the device is online; nil when the entry carried no module state.
    public let online: Bool?
    /// The time of the device's last report of any value; nil when the entry carried none.
    public let lastReport: Date?
    /// The values the cloud kept, by dp id (empty when the entry carried none).
    public let dps: [String: TuyaJSON]

    public init(online: Bool?, lastReport: Date?, dps: [String: TuyaJSON]) {
        self.online = online
        self.lastReport = lastReport
        self.dps = dps
    }

    /// Reads one raw list device. `dpMaxTime` and `dps` are read tolerantly: from the entry or from
    /// its `dataPointInfo`, a number or a numeric string, `dps` an object or a JSON string.
    static func parse(_ raw: TuyaJSONObject) -> TuyaCloudListState {
        let info = raw["dataPointInfo"]?.objectValue
        // A device that never reported carries 0: that is "no report", not 1 January 1970.
        let stamp = (raw["dpMaxTime"] ?? info?["dpMaxTime"]).flatMap(milliseconds).flatMap { $0 > 0 ? $0 : nil }
        var kept: [String: TuyaJSON] = [:]
        var dps = raw["dps"] ?? info?["dps"]
        if case .string(let text)? = dps { dps = try? TuyaJSON.parse(text) }
        for member in dps?.objectValue?.members ?? [] where !member.value.isNull { kept[member.key] = member.value }
        return TuyaCloudListState(online: online(of: raw), lastReport: stamp.map { Date(timeIntervalSince1970: $0 / 1000) },
                                  dps: kept)
    }

    private static func online(of device: TuyaJSONObject) -> Bool? {
        guard let modules = device["moduleMap"]?.objectValue else { return nil }
        let states = modules.members.compactMap { $0.value.objectValue?["isOnline"] }
        return states.isEmpty ? nil : states.contains(.bool(true))
    }

    private static func milliseconds(_ value: TuyaJSON) -> Double? {
        switch value {
        case .int(let number): return Double(number)
        case .double(let number): return number.isFinite ? number : nil
        case .string(let text): return Double(text)
        default: return nil
        }
    }
}

extension TuyaCloudClient {
    /// {device id: list state} for the whole account from one list call: the online flag
    /// (as `deviceOnline`), the last report and the kept values.
    public func deviceListStates() async throws -> [String: TuyaCloudListState] {
        let devices = try await withSessionRetry { try await rawDevices() }
        var mapping: [String: TuyaCloudListState] = [:]
        for device in devices {
            guard let id = device["devId"]?.stringValue, !id.isEmpty else { continue }
            mapping[id] = TuyaCloudListState.parse(device)
        }
        return mapping
    }
}
