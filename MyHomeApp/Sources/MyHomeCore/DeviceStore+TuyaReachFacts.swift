// What the Mac knows about each plain Tuya device's reachability (design: docs/reachability-design.md
// section 2), fed to the shared HomeReach model. The store records facts as evidence arrives (a LAN
// answer, a cloud report, an advert, a read, a tap) and builds `ReachFacts` from them on demand; the
// state, the power knowledge and every word come from HomeReach, never from here.
import Foundation
import HomeReach
import NativeBackend

/// Facts that change with every advert. Held by reference so recording them does not republish the
/// store (the UI redraws when a decision changes, see `recomputeTuyaReach`).
public final class TuyaReachLive: @unchecked Sendable {
    var heard: [String: Date] = [:]
    /// Devices the bridge holds Bluetooth keys for, so "not heard by this Mac" is a real fact.
    var capable: Set<String> = []
}

/// The Mac's reach facts, tap results and hidden devices for plain Tuya devices.
public struct TuyaReachBook {
    /// The facts this app has recorded for one device.
    struct Record: Equatable {
        var lanAnsweredAt: Date?
        var cloudLastReport: Date?
        var cloudKeptPower: Bool?
        var ourRead: OurRead?
        var lastProbeFailedAt: Date?
        var unconfirmedWriteAt: Date?
    }

    var records: [String: Record] = [:]
    /// How the last tap or Check again ended, per device (cleared when the device confirms a value).
    public internal(set) var outcomes: [String: TapOutcome] = [:]
    /// Devices with a tap in flight ("Trying…").
    public internal(set) var trying: Set<String> = []
    /// Devices with a Check again in flight.
    public internal(set) var probing: Set<String> = []
    /// Devices hidden from Home, with the time they were hidden.
    var hidden: [String: Date] = [:]
    /// The last decision logged per device, so a line is written only when it changes.
    var signatures: [String: String] = [:]
    /// Bumped when a decision changed, so views that read time-dependent facts redraw.
    public internal(set) var revision = 0
    /// Nil when the settings are missing or unusable: power then reads as unknown everywhere.
    var config: ReachConfig?
    var defaults: UserDefaults?
    var now: () -> Date = { Date() }
    var log: (String) -> Void = { text in AppLog.store.notice("\(text, privacy: .public)") }
    let live = TuyaReachLive()

    init(config: ReachConfig?, defaults: UserDefaults?) {
        self.config = config
        self.defaults = defaults
        if let stored = defaults?.dictionary(forKey: DeviceStore.tuyaHiddenStorageKey) as? [String: Double] {
            hidden = stored.mapValues { Date(timeIntervalSince1970: $0) }
        }
    }
}

extension DeviceStore {
    /// The reach settings, when the app has them.
    public var reachSettings: ReachSettings? { tuyaReach.config?.settings }

    /// The facts about one plain Tuya device, as this app knows them now.
    public func reachFacts(for device: Device) -> ReachFacts {
        let record = tuyaReach.records[device.id] ?? TuyaReachBook.Record()
        return ReachFacts(hasLANPath: true, lanAnsweredAt: record.lanAnsweredAt, cloudOnline: cloudOnline[device.id],
                          cloudLastReport: record.cloudLastReport, bluetoothHeardAt: tuyaReach.live.heard[device.id],
                          bluetoothOnly: false, hasWifi: true, ourRead: record.ourRead,
                          cloudKeptPower: record.cloudKeptPower,
                          probing: tuyaReach.trying.contains(device.id) || tuyaReach.probing.contains(device.id),
                          lastProbeFailedAt: record.lastProbeFailedAt, unconfirmedWriteAt: record.unconfirmedWriteAt,
                          hasBluetooth: tuyaReach.live.capable.contains(device.id))
    }

    /// The state and power knowledge of a plain Tuya device; nil without reach settings.
    public func reachAssessment(for device: Device) -> ReachAssessment? {
        guard let settings = reachSettings else { return nil }
        return ReachAssessment(reachFacts(for: device), now: tuyaReach.now(), settings: settings)
    }

    /// What may be claimed about the device's power. Without reach settings, nothing: unknown.
    public func tuyaPower(_ device: Device) -> PowerKnowledge {
        reachAssessment(for: device)?.power ?? .unknown
    }

    /// The words of the reach model, in the reader's locale.
    public var reachPresenter: ReachPresenter {
        ReachPresenter(locale: .current, calendar: .current, here: ReachText(.thisMac).string)
    }

    // MARK: - Recording evidence

    func updateRecord(_ id: String, _ change: (inout TuyaReachBook.Record) -> Void) {
        var record = tuyaReach.records[id] ?? TuyaReachBook.Record()
        let before = record
        change(&record)
        if record != before { tuyaReach.records[id] = record }
    }

    /// The device answered a read or a write with its own value (or none): `power` is nil when the
    /// answer carried no power data point. A cloud answer counts only while the cloud calls the device
    /// online: the cloud keeps the last value of an offline device, and that is not a read of it.
    /// A newer read ends any "sent, not confirmed" doubt.
    func noteTuyaRead(_ id: String, power: Bool?, via: ReachPath) {
        let now = tuyaReach.now()
        if via == .cloud, cloudOnline[id] != true { return }
        updateRecord(id) { record in
            record.ourRead = OurRead(power: power, at: now, via: via)
            if via == .lan { record.lanAnsweredAt = now }
            if via == .cloud, let power { record.cloudKeptPower = power }
            record.unconfirmedWriteAt = nil
        }
        if tuyaReach.outcomes[id] != nil { tuyaReach.outcomes[id] = nil }
        recomputeTuyaReach()
    }

    /// A status or write answer from the device, as the store applies it: a power value is a read; an
    /// answer without one (a sensor, a speed-only echo) shows the LAN answered but changes no value.
    func noteTuyaStatus(_ id: String, decoded: [String: DPSValue], via: ReachPath) {
        if let power = decoded[Self.tuyaPowerDp]?.boolValue {
            noteTuyaRead(id, power: power, via: via)
        } else if via == .lan {
            let now = tuyaReach.now()
            updateRecord(id) { $0.lanAnsweredAt = now }
        }
    }

    /// The path a bridge reply's `via` tag names: none is the LAN, "bluetooth" Bluetooth, anything else the cloud.
    nonisolated static func replyPath(_ via: Any?) -> ReachPath {
        guard let tag = via as? String, !tag.isEmpty else { return .lan }
        return tag == NativeBridge.bluetoothSource ? .bluetooth : .cloud
    }

    /// A write went out and nothing confirmed it: every older value may be stale now.
    func noteTuyaUnconfirmedWrite(_ id: String) {
        let now = tuyaReach.now()
        updateRecord(id) { $0.unconfirmedWriteAt = now }
    }

    /// A tap or Check again found no path that answered.
    func noteTuyaProbeFailed(_ id: String) {
        let now = tuyaReach.now()
        updateRecord(id) { $0.lastProbeFailedAt = now }
    }

    /// The cloud list's last report and kept power, from the `cloudstatus` reply's `reports`.
    func applyCloudReports(from reply: [String: Any]) {
        guard let reports = reply[NativeBridge.cloudReportsKey] as? [String: Any] else { return }
        for (id, value) in reports {
            guard let report = value as? [String: Any] else { continue }
            let stamp = (report[NativeBridge.reportLastReportKey] as? NSNumber)?.doubleValue
            let power = report[NativeBridge.reportPowerKey] as? Bool
            updateRecord(id) { record in
                if let stamp { record.cloudLastReport = Date(timeIntervalSince1970: stamp / Self.millisecondsPerSecond) }
                record.cloudKeptPower = power ?? record.cloudKeptPower
            }
        }
        releaseReportedHidden()
        recomputeTuyaReach()
    }

    /// When each device's last advert was heard, from the nearby reply's `heard` (seconds since 1970).
    /// Held by reference: an advert alone never republishes the store.
    func applyHeardTimes(_ raw: Any?) {
        guard let times = raw as? [String: Any] else { return }
        var heard: [String: Date] = [:]
        for (id, value) in times {
            if let seconds = (value as? NSNumber)?.doubleValue { heard[id] = Date(timeIntervalSince1970: seconds) }
        }
        tuyaReach.live.heard = heard
    }

    nonisolated static let millisecondsPerSecond: Double = 1000
    /// The data point every plain Tuya switch reports its power on (the same dp the writes use).
    nonisolated static let tuyaPowerDp = "1"

    // MARK: - Decision log

    /// Writes one notice line per plain Tuya device whose reach decision changed (state or power
    /// knowledge), like the Briturn reachability line: public device id and the inputs. The time-
    /// dependent decisions (a hold that ran out) are found here too, so the poll calls this each cycle.
    public func recomputeTuyaReach() {
        guard let settings = reachSettings else { return }
        let now = tuyaReach.now()
        var changed = false
        for device in devices where isPlainTuya(device) {
            let facts = reachFacts(for: device)
            let assessment = ReachAssessment(facts, now: now, settings: settings)
            let signature = "\(assessment.state)|\(assessment.power)"
            guard tuyaReach.signatures[device.id] != signature else { continue }
            tuyaReach.signatures[device.id] = signature
            changed = true
            tuyaReach.log(Self.reachLogLine(device.id, assessment, facts, now: now))
        }
        if changed { tuyaReach.revision &+= 1 }
    }

    /// `MyHome: tuya reach id=<id> state=<state> power=<power> (lan=<age> cloud=<online> report=<age> heard=<age> read=<via age> probing=<bool> failed=<age>)`.
    nonisolated static func reachLogLine(_ id: String, _ assessment: ReachAssessment, _ facts: ReachFacts, now: Date) -> String {
        func age(_ date: Date?) -> String { date.map { "\(Int(now.timeIntervalSince($0)))s" } ?? "nil" }
        let cloud = facts.cloudOnline.map { $0 ? "true" : "false" } ?? "nil"
        let read = facts.ourRead.map { "\($0.via) \(age($0.at))" } ?? "nil"
        return "MyHome: tuya reach id=\(id) state=\(assessment.state) power=\(assessment.power) (lan=\(age(facts.lanAnsweredAt)) cloud=\(cloud) report=\(age(facts.cloudLastReport)) heard=\(age(facts.bluetoothHeardAt)) read=\(read) probing=\(facts.probing) failed=\(age(facts.lastProbeFailedAt)))"
    }
}
