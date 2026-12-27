import Foundation
import NativeBackend

extension DeviceStore {
    static let cloudStatusPollTimeout: TimeInterval = 90

    /// Between full syncs: a status read the cloud never answered runs again at the next cycle, once,
    /// and a red badge is read again every `cloudOfflineRecheckInterval`.
    var isCloudStatusDue: Bool { cloudStatusReach.retryDue || needsOfflineRecheckNow() }

    /// The poll's status read. Only its misses count toward the quick retry: a "Check again" or a
    /// scene reads with a shorter timeout, and its miss must not use the retry up.
    func pollCloudStatus() async {
        if await !readCloudStatus(timeout: Self.cloudStatusPollTimeout) { cloudStatusReach.missed(NativeBridge.unreachedKey) }
    }

    /// A status read on demand, outside the poll.
    public func refreshCloudStatus(timeout: TimeInterval) async {
        _ = await readCloudStatus(timeout: timeout)
    }

    /// Slow-cycle companion to cloudSync: refreshes the cloud connect map that
    /// the card and detail badges read. Failures leave prior values intact; the badge stays neutral
    /// if there are none. False when the cloud gave no answer; any answer, a refusal too, ends the wait
    /// for a retry.
    private func readCloudStatus(timeout: TimeInterval) async -> Bool {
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
            if reply[NativeBridge.unreachedKey] as? Bool == true { return cloudStatusUnanswered() }
            if ok { try applyCloudStatus(reply) }
        } catch BridgeError.timeout {
            return cloudStatusUnanswered()
        } catch {
            AppLog.store.error("MyHome: cloudstatus unreadable")
        }
        cloudStatusReach.answered()
        return true
    }

    private func cloudStatusUnanswered() -> Bool {
        AppLog.store.error("MyHome: cloudstatus got no answer")
        return false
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
