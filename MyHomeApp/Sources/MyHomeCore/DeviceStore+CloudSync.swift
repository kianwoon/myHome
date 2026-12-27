import Foundation
import NativeBackend

extension DeviceStore {
    /// A sync that missed the cloud runs again at the next cycle, not a full interval later.
    var isCloudSyncDue: Bool { cloudReach.retryDue || cyclesSinceCloudSync >= Self.cloudStatusPollCycles }

    /// Merges cloud-authoritative names/roster into devices.json (bridge side)
    /// and re-reads the roster so new/renamed devices appear immediately.
    public func cloudSync() async {
        await syncBriturnCloud()
        guard !isCloudSyncing else { return }
        isCloudSyncing = true
        defer { isCloudSyncing = false }
        lastCloudSync = Date()
        cyclesSinceCloudSync = 0

        do {
            let reply = try await bridge.request(["cmd": "cloudsync"], timeout: 20)
            guard reply["ok"] as? Bool == true else {
                cloudSyncFailed(reply["error"] as? String ?? "Cloud sync failed.",
                                unreached: reply[NativeBridge.unreachedKey] as? Bool == true)
                return
            }
            cloudReach.answered()
            errorText = nil
            await refresh()
        } catch {
            var unreached = false
            if case BridgeError.timeout = error { unreached = true }
            cloudSyncFailed(error.localizedDescription, unreached: unreached)
        }
    }

    /// The first time the cloud is not reached is left to the retry at the next cycle, and the user
    /// is told when that misses too. Any other failure is told at once.
    private func cloudSyncFailed(_ reason: String, unreached: Bool) {
        AppLog.store.error("MyHome: cloudsync failed unreached=\(unreached, privacy: .public) reason=\(reason, privacy: .public)")
        if unreached { cloudReach.missed(reason) } else { cloudReach.answered() }
        if !cloudReach.retryDue { errorText = reason }
    }

    /// Identity (names, rooms) changed in another app — the phone app or Smart Life — should show
    /// when the user comes back to this one, not a full sync interval later. Activating the app
    /// re-syncs when the last sync is at least this old (keeps app switching from spamming calls).
    public static let cloudSyncOnActivateMinAge: TimeInterval = 60

    /// App activation: re-syncs identity (rooms, names) unless a sync started within
    /// `cloudSyncOnActivateMinAge`, so a change made in another app shows on return.
    public func cloudSyncOnActivate(now: Date = Date()) async {
        if let last = lastCloudSync, now.timeIntervalSince(last) < Self.cloudSyncOnActivateMinAge { return }
        await cloudSync()
    }
}
