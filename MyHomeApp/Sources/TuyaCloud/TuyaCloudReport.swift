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

    /// Reads one raw list device through the one shared list parser (`TuyaCloudListState`), so the
    /// Mac and the iPhone read `dpMaxTime` and `dps` the same way; a device with neither gives nil.
    public static func parse(_ raw: TuyaJSONObject, powerDpId: String) -> TuyaCloudReport? {
        let state = TuyaCloudListState.parse(raw)
        let stamp = state.lastReport.map { Int(($0.timeIntervalSince1970 * 1000).rounded()) }
        var power: Bool?
        switch state.dps[powerDpId] {
        case .bool(let flag)?: power = flag
        case .int(let number)?: power = number != 0
        default: power = nil
        }
        guard stamp != nil || power != nil else { return nil }
        return TuyaCloudReport(lastReportMilliseconds: stamp, power: power)
    }
}
