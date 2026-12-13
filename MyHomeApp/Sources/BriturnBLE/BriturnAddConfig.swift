import Foundation

/// The `briturnAdd` plist dictionary: every tunable of adding a new Briturn light over Bluetooth.
/// Optional in the plist: without it the nearby screen offers no "Add" for Briturn lights.
public struct BriturnAddConfig: Decodable, Equatable, Sendable {
    /// Opening the Bluetooth link.
    public let connectTimeoutSeconds: Double
    /// Waiting for the reply to one read command (cmd 1, 7, 30, 31, and the cmd 3 poll).
    public let replyTimeoutSeconds: Double
    /// Optional: until a light has answered, the first try of a command waits only this long before
    /// the other header version is tried (a light answers in ~1.5 s; the wrong header never does).
    public let headerProbeSeconds: Double?
    /// Optional: a Wi-Fi add stops before changing anything when the light has been on longer than
    /// this (Briturn's app uses 300); the user is asked to switch it off and on first.
    public let maxPoweredSeconds: Int?
    /// Networks shown from "Scan nearby Wi-Fi" (strongest first).
    public let scanMaxNetworks: Int
    /// Pause after "disconnect Wi-Fi" (cmd 2) before the router is set.
    public let disconnectSettleSeconds: Double
    /// Router join: the cmd 3 poll interval and how many polls.
    public let joinPollIntervalSeconds: Double
    public let joinPollAttempts: Int
    /// cmd 3 `state` values that mean "joined" (the doc has 4 and 6).
    public let joinSuccessStates: [Int]
    /// Which key of `/app/device/wifi/server` carries the "ip,port" pushed with cmd 5 ("server" or "serverOld").
    public let serverKey: String
    /// Optional `app` value of cmd 5 (unknown; omitted when absent).
    public let serverApp: String?
    /// After cmd 5: the cmd 7 poll interval and how many polls.
    public let netStatePollIntervalSeconds: Double
    public let netStatePollAttempts: Int
    /// After the router join: the cloud `wifi/add` poll interval and how many polls.
    public let cloudPollIntervalSeconds: Double
    public let cloudPollAttempts: Int
    /// Manufacturer ids whose net-type command is cmd 28 (raw byte) instead of cmd 9 ("protocol 2").
    public let protocol2Manufacturers: [Int]
    /// Manufacturer ids of Wi-Fi + Bluetooth lights (`encryptType` TYPE_1; others TYPE_2).
    public let wifiBleManufacturers: [Int]
    /// Optional: manufacturer ids of Bluetooth-only lights. With `wifiBleManufacturers`, these are
    /// the lights Briturn's app offers "Bluetooth local mode" for.
    public let bleManufacturers: [Int]?

    public func validate() throws {
        func positive(_ value: Double, _ key: CodingKeys) throws {
            guard value > 0, value.isFinite else { throw BriturnAddConfigError.invalid(key.rawValue) }
        }
        try positive(connectTimeoutSeconds, .connectTimeoutSeconds)
        try positive(replyTimeoutSeconds, .replyTimeoutSeconds)
        if let headerProbeSeconds { try positive(headerProbeSeconds, .headerProbeSeconds) }
        if let maxPoweredSeconds, maxPoweredSeconds <= 0 { throw BriturnAddConfigError.invalid(CodingKeys.maxPoweredSeconds.rawValue) }
        try positive(joinPollIntervalSeconds, .joinPollIntervalSeconds)
        try positive(netStatePollIntervalSeconds, .netStatePollIntervalSeconds)
        try positive(cloudPollIntervalSeconds, .cloudPollIntervalSeconds)
        guard disconnectSettleSeconds >= 0, disconnectSettleSeconds.isFinite else {
            throw BriturnAddConfigError.invalid(CodingKeys.disconnectSettleSeconds.rawValue)
        }
        guard scanMaxNetworks > 0 else { throw BriturnAddConfigError.invalid(CodingKeys.scanMaxNetworks.rawValue) }
        guard joinPollAttempts > 0 else { throw BriturnAddConfigError.invalid(CodingKeys.joinPollAttempts.rawValue) }
        guard netStatePollAttempts > 0 else { throw BriturnAddConfigError.invalid(CodingKeys.netStatePollAttempts.rawValue) }
        guard cloudPollAttempts > 0 else { throw BriturnAddConfigError.invalid(CodingKeys.cloudPollAttempts.rawValue) }
        guard !joinSuccessStates.isEmpty else { throw BriturnAddConfigError.invalid(CodingKeys.joinSuccessStates.rawValue) }
        guard !serverKey.isEmpty else { throw BriturnAddConfigError.invalid(CodingKeys.serverKey.rawValue) }
    }

    enum CodingKeys: String, CodingKey {
        case connectTimeoutSeconds, replyTimeoutSeconds, headerProbeSeconds, maxPoweredSeconds, scanMaxNetworks, disconnectSettleSeconds
        case joinPollIntervalSeconds, joinPollAttempts, joinSuccessStates, serverKey, serverApp
        case netStatePollIntervalSeconds, netStatePollAttempts, cloudPollIntervalSeconds, cloudPollAttempts
        case protocol2Manufacturers, wifiBleManufacturers, bleManufacturers
    }

    /// Memberwise init for hosts and tests.
    public init(connectTimeoutSeconds: Double, replyTimeoutSeconds: Double, scanMaxNetworks: Int,
                disconnectSettleSeconds: Double, joinPollIntervalSeconds: Double, joinPollAttempts: Int,
                joinSuccessStates: [Int], serverKey: String, serverApp: String?,
                netStatePollIntervalSeconds: Double, netStatePollAttempts: Int,
                cloudPollIntervalSeconds: Double, cloudPollAttempts: Int,
                protocol2Manufacturers: [Int], wifiBleManufacturers: [Int], headerProbeSeconds: Double? = nil,
                bleManufacturers: [Int]? = nil, maxPoweredSeconds: Int? = nil) {
        self.bleManufacturers = bleManufacturers
        self.maxPoweredSeconds = maxPoweredSeconds
        self.connectTimeoutSeconds = connectTimeoutSeconds
        self.replyTimeoutSeconds = replyTimeoutSeconds
        self.headerProbeSeconds = headerProbeSeconds
        self.scanMaxNetworks = scanMaxNetworks
        self.disconnectSettleSeconds = disconnectSettleSeconds
        self.joinPollIntervalSeconds = joinPollIntervalSeconds
        self.joinPollAttempts = joinPollAttempts
        self.joinSuccessStates = joinSuccessStates
        self.serverKey = serverKey
        self.serverApp = serverApp
        self.netStatePollIntervalSeconds = netStatePollIntervalSeconds
        self.netStatePollAttempts = netStatePollAttempts
        self.cloudPollIntervalSeconds = cloudPollIntervalSeconds
        self.cloudPollAttempts = cloudPollAttempts
        self.protocol2Manufacturers = protocol2Manufacturers
        self.wifiBleManufacturers = wifiBleManufacturers
    }
}

public enum BriturnAddConfigError: Error, Equatable {
    /// The key name only.
    case invalid(String)
}

/// The add flow's progress log. Lines never carry the Wi-Fi name or password, the Briturn session
/// or a cloud body: command ids, lengths, key names, numeric codes and non-secret device fields.
public final class BriturnAddLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    /// Called with each line (the host mirrors it to os.Logger).
    private let sink: (@Sendable (String) -> Void)?

    public init(sink: (@Sendable (String) -> Void)? = nil) { self.sink = sink }

    public func add(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
        sink?(line)
    }

    public var text: String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}
