import Foundation

/// A way this app can reach a device.
public enum ReachPath: String, Sendable, Equatable, CaseIterable {
    case lan
    case cloud
    case bluetooth
}

/// A value this app read itself from the device, and how and when.
public struct OurRead: Sendable, Equatable {
    /// The power value; nil when the read answered but carried no power data point (a fan that
    /// reports nothing over Bluetooth), so there is no value to show from it.
    public let power: Bool?
    public let at: Date
    public let via: ReachPath

    public init(power: Bool?, at: Date, via: ReachPath) {
        self.power = power
        self.at = at
        self.via = via
    }
}

/// Everything one app knows about one device's reachability, per the facts table in the design
/// (docs/reachability-design.md section 2). Each app fills only the facts it can have: the
/// iPhone has no LAN path, so `hasLANPath` is false and `lanAnsweredAt` stays nil there.
public struct ReachFacts: Sendable, Equatable {
    /// This app can talk to devices on the home network (Mac true, iPhone false).
    public var hasLANPath: Bool
    /// When the device last answered on the LAN.
    public var lanAnsweredAt: Date?
    /// The cloud's view: true online, false offline, nil not fetched yet.
    public var cloudOnline: Bool?
    /// When the cloud last got any report from the device (`dpMaxTime`). Not "offline since".
    public var cloudLastReport: Date?
    /// When THIS app last heard an advert from the device (never a connection, never another app).
    public var bluetoothHeardAt: Date?
    /// The device has no Wi-Fi path at all (Briturn lights, the Kitchen Fan).
    public var bluetoothOnly: Bool
    /// The device can join Wi-Fi (its page may offer Connect to Wi-Fi).
    public var hasWifi: Bool
    /// The last value this app read itself.
    public var ourRead: OurRead?
    /// The power value the cloud kept from the device's last report.
    public var cloudKeptPower: Bool?
    /// A probe (a tap, Check again, a page opening) is running now.
    public var probing: Bool
    /// When the last probe or tap found nothing reachable.
    public var lastProbeFailedAt: Date?
    /// When a write went out but the device never confirmed it (the outcome "sent, not
    /// confirmed"). The value is then unknown until something newer arrives.
    public var unconfirmedWriteAt: Date?
    /// This app holds Bluetooth keys for the device, so "not heard" is a real fact worth a line.
    public var hasBluetooth: Bool

    public init(hasLANPath: Bool, lanAnsweredAt: Date? = nil, cloudOnline: Bool? = nil, cloudLastReport: Date? = nil,
                bluetoothHeardAt: Date? = nil, bluetoothOnly: Bool = false, hasWifi: Bool = true,
                ourRead: OurRead? = nil, cloudKeptPower: Bool? = nil, probing: Bool = false,
                lastProbeFailedAt: Date? = nil, unconfirmedWriteAt: Date? = nil, hasBluetooth: Bool = false) {
        self.hasBluetooth = hasBluetooth
        self.hasLANPath = hasLANPath
        self.lanAnsweredAt = lanAnsweredAt
        self.cloudOnline = cloudOnline
        self.cloudLastReport = cloudLastReport
        self.bluetoothHeardAt = bluetoothHeardAt
        self.bluetoothOnly = bluetoothOnly
        self.hasWifi = hasWifi
        self.ourRead = ourRead
        self.cloudKeptPower = cloudKeptPower
        self.probing = probing
        self.lastProbeFailedAt = lastProbeFailedAt
        self.unconfirmedWriteAt = unconfirmedWriteAt
    }
}
