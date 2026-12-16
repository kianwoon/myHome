import Foundation

/// What the cloud's device list says about one device's last report: when the device last sent
/// any data (`dpMaxTime`, milliseconds since 1970) and the power value the cloud kept from it.
/// This is not "offline since", and the kept value is only as current as that report.
public struct TuyaCloudReport: Sendable, Equatable {
    /// `dpMaxTime` in milliseconds since 1970; nil when the list carried none.
    public let lastReportMilliseconds: Int?
    /// The kept value of the power data point; nil when the list carried none.
    public let power: Bool?

    public init(lastReportMilliseconds: Int?, power: Bool?) {
        self.lastReportMilliseconds = lastReportMilliseconds
        self.power = power
    }

    /// Reads one raw list device. Both fields are read tolerantly (a number or a numeric string;
    /// `dps` as an object or as a JSON string); a device with neither gives nil.
    public static func parse(_ raw: TuyaJSONObject, powerDpId: String) -> TuyaCloudReport? {
        let stamp = raw["dpMaxTime"].flatMap(Self.milliseconds)
        var power: Bool?
        var dps = raw["dps"]
        if case .string(let text)? = dps { dps = try? TuyaJSON.parse(text) }
        if let value = dps?.objectValue?[powerDpId] {
            switch value {
            case .bool(let flag): power = flag
            case .int(let number): power = number != 0
            default: power = nil
            }
        }
        guard stamp != nil || power != nil else { return nil }
        return TuyaCloudReport(lastReportMilliseconds: stamp, power: power)
    }

    private static func milliseconds(_ value: TuyaJSON) -> Int? {
        switch value {
        case .int(let number): return number
        case .double(let number): return number.isFinite ? Int(number) : nil
        case .string(let text): return Int(text)
        default: return nil
        }
    }
}
