import Foundation

extension DeviceStore {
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
