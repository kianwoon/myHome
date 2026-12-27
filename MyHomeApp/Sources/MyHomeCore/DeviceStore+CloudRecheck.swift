import Foundation
import NativeBackend

extension DeviceStore {
    /// Between full syncs: a status read the cloud never answered runs again at the next cycle, once,
    /// and a red badge is read again every `cloudOfflineRecheckInterval`.
    var isCloudStatusDue: Bool { cloudStatusReach.retryDue || needsOfflineRecheckNow() }

    /// Slow-cycle companion to cloudSync: refreshes the cloud connect map that
    /// the card and detail badges read. Failures leave prior values intact; the badge stays neutral
    /// if there are none.
    public func refreshCloudStatus(timeout: TimeInterval = 90) async {
        // Stamped at the start so a failing or slow bridge call is still
        // throttled to one attempt per recheck interval.
        lastCloudStatusRefresh = Date()
        do {
            let reply = try await bridge.request(["cmd": "cloudstatus"], timeout: timeout)
            // General rule: an env-level cloud failure is a distinct fact
            // from per-device offline; only a bridge-reported capability
            // flag flips it, so a transient cloud outage can't.
            let ok = reply["ok"] as? Bool == true
            cloudEnvBroken = !ok && (reply["cloud_capable"] as? Bool) == false
            noteCloudStatus(unreached: reply[NativeBridge.unreachedKey] as? Bool == true)
            if ok { try applyCloudStatus(reply) }
        } catch BridgeError.timeout {
            noteCloudStatus(unreached: true)
        } catch {
            noteCloudStatus(unreached: false)
        }
    }

    private func noteCloudStatus(unreached: Bool) {
        guard unreached else { return cloudStatusReach.answered() }
        AppLog.store.error("MyHome: cloudstatus got no answer")
        cloudStatusReach.missed(NativeBridge.unreachedKey)
    }

    private func applyCloudStatus(_ reply: [String: Any]) throws {
        guard let raw = reply["status"] else { return }
        let data = try JSONSerialization.data(withJSONObject: raw)
        var statuses = try JSONDecoder().decode([String: Bool].self, from: data)
        for item in briturnCloudDevices.values { statuses[item.canonicalID] = cloudOnline[item.canonicalID] ?? item.online }
        cloudOnline = statuses
        applyCloudReports(from: reply)
        recomputeTuyaReach()
    }

    /// True when any non-briturn device has a red cloud badge (`false`) and at
    /// least `interval` seconds passed since the last cloud-status refresh
    /// (nil lastRefresh counts as elapsed). Briturn entries are merged from the
    /// separate briturn cloud and never trigger a bridge `cloudstatus` re-fetch.
    nonisolated static func needsOfflineRecheck(cloudOnline: [String: Bool], briturnIDs: Set<String>,
                                    lastRefresh: Date?, now: Date, interval: TimeInterval) -> Bool {
        guard cloudOnline.contains(where: { $0.value == false && !briturnIDs.contains($0.key) }) else { return false }
        guard let lastRefresh else { return true }
        return now.timeIntervalSince(lastRefresh) >= interval
    }

    func needsOfflineRecheckNow() -> Bool {
        var briturnIDs = Set(briturnCloudDevices.keys)
        for device in bridgeRoster where device.category.lowercased() == "briturn" { briturnIDs.insert(device.id) }
        return Self.needsOfflineRecheck(cloudOnline: cloudOnline, briturnIDs: briturnIDs,
                                        lastRefresh: lastCloudStatusRefresh, now: Date(),
                                        interval: Self.cloudOfflineRecheckInterval)
    }
}
