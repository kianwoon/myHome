import Foundation

/// The shared reach states S0 to S5 (design section 4).
public enum ReachState: String, Sendable, Equatable, CaseIterable {
    /// S0: launch (nothing known yet) or a probe is running.
    case checking
    /// S1: answered on home Wi-Fi recently (Mac only).
    case readyLAN
    /// S2: the cloud says online.
    case readyCloud
    /// S3: cloud offline or unknown, no LAN, and this app heard the device over Bluetooth within the hold.
    case nearby
    /// S4: no path answered and the device was not heard within the hold.
    case notResponding
    /// S5: cloud offline and its last report is older than `quietAfterDays`.
    case goneQuiet

    /// S1 or S2: a live value is available from the device's own path.
    public var isReady: Bool { self == .readyLAN || self == .readyCloud }
}

extension ReachFacts {
    /// True while the Bluetooth hold keeps the device "nearby": an advert was heard within
    /// `nearbyHoldSeconds`, and no probe or tap failed after that advert (R6). The 30 s heard
    /// window of the router plays no part: only silence for the whole hold ends it.
    public func nearbyHeld(now: Date, settings: ReachSettings) -> Bool {
        guard let heard = bluetoothHeardAt else { return false }
        if let failed = lastProbeFailedAt, failed > heard { return false }
        return now.timeIntervalSince(heard) <= settings.nearbyHoldSeconds
    }

    /// True when the device answered on the LAN within `lanFreshSeconds` (only where this app has a LAN path).
    func lanFresh(now: Date, settings: ReachSettings) -> Bool {
        guard hasLANPath, let answered = lanAnsweredAt else { return false }
        return now.timeIntervalSince(answered) <= settings.lanFreshSeconds
    }

    /// Connect to Wi-Fi is offered while the device is nearby over Bluetooth (heard by this app) and
    /// can join Wi-Fi. A Bluetooth-only device that has Wi-Fi hardware but was never joined (the
    /// Kitchen Fan) is offered it too; a Briturn light (`hasWifi` false) is not.
    public func offersConnectToWifi(state: ReachState) -> Bool {
        state == .nearby && hasWifi
    }
}

/// The reach state for one device on this app, in this order (first match wins):
/// 1. a probe is running: checking;
/// 2. a Bluetooth-only device: nearby while held, else not responding (it has no other path,
///    so a stale cloud report never makes it "quiet");
/// 3. answered on LAN recently: readyLAN;
/// 4. cloud online: readyCloud;
/// 5. Bluetooth hold: nearby (ahead of quiet, so a device heard now keeps Connect to Wi-Fi);
/// 6. cloud not fetched yet and nothing else known: checking;
/// 7. cloud offline and last report older than `quietAfterDays`: goneQuiet;
/// 8. otherwise notResponding.
/// Bluetooth alone never gives readyLAN or readyCloud.
public func state(_ facts: ReachFacts, now: Date, settings: ReachSettings) -> ReachState {
    if facts.probing { return .checking }
    if facts.bluetoothOnly {
        return facts.nearbyHeld(now: now, settings: settings) ? .nearby : .notResponding
    }
    if facts.lanFresh(now: now, settings: settings) { return .readyLAN }
    if facts.cloudOnline == true { return .readyCloud }
    if facts.nearbyHeld(now: now, settings: settings) { return .nearby }
    guard facts.cloudOnline == false else { return .checking }
    if let last = facts.cloudLastReport, now.timeIntervalSince(last) > settings.quietAfterSeconds { return .goneQuiet }
    return .notResponding
}
