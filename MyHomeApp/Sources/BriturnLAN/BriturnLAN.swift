import Foundation

/// Briturn/Zengge LAN control (port of bridge.py:908-1960). See docs/swift-backend-port.md
/// (milestone C). The wire format is the Zengge "2014 protocol" family plus the
/// firmware >= 10 "3B" command family and the "E0" on-bulb timer table.
public enum BriturnLAN {}

/// Protocol mandates: byte values the bulbs define. Tunables (ports, timeouts,
/// broadcast addresses, the discovery probe) live in `BriturnLANConfig`.
enum BriturnWire {
    // Legacy (firmware < 10) packets.
    static let query: [UInt8] = [0x81, 0x8A, 0x8B]
    static let legacyOn: [UInt8] = [0x71, 0x23]
    static let legacyOff: [UInt8] = [0x71, 0x24]
    static let legacyColourHead: UInt8 = 0x31
    static let legacyColourApplyWhite: UInt8 = 0xF0
    static let legacyColourTail: UInt8 = 0xAA
    static let powerOnByte: UInt8 = 0x23
    static let cctHead: [UInt8] = [0x3B, 0xB1, 0x00, 0x00, 0x00]
    static let cctTail: [UInt8] = [0x00, 0x00, 0x1E, 0x00, 0x00]
    static let cctMax = 100
    // State frame: anchored on this preamble; field offsets.
    static let framePreamble: [UInt8] = [0x81, 0x5F]
    static let frameLength = 14
    static let frameWarmIndex = 9
    static let frameFirmwareIndex = 10
    static let frameCoolIndex = 11
    // Firmware >= this uses the mobile-app "3B" command family.
    static let newFirmwareMin = 10
    static let newHead: UInt8 = 0x3B
    static let newPowerOn: UInt8 = 0x23
    static let newPowerOff: UInt8 = 0x24
    static let newOpHSV: UInt8 = 0xA1
    static let newOpBrightness: UInt8 = 0x01
    static let newPayloadLength = 12
    static let hueMax = 180
    static let hsvTail: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x1E, 0x00, 0x00]
    static let percentMax = 100
    /// Largest value of one colour channel.
    static let channelMax = 255
    /// Roster id of a discovered bulb is this prefix + the normalized MAC.
    static let idPrefix = "briturn-"
    // Timers.
    static let timerCount = 6
    static let legacyTimerLength = 14
    static let legacyGetTimers: [UInt8] = [0x22, 0x2A, 0x2B, 0x0F]
    static let legacySetTimeHead: UInt8 = 0x10
    static let legacySetTimeTail: [UInt8] = [0x00, 0x0F]
    static let legacyWriteHead: UInt8 = 0x21
    static let legacyWriteTail: [UInt8] = [0x00, 0xF0]
    static let legacySlotActive: UInt8 = 0xF0
    static let legacySlotInactive: UInt8 = 0x0F
    static let legacySlotColour: UInt8 = 0x61
    static let e0Query: [UInt8] = [0xE0, 0x06]
    static let e0Set: [UInt8] = [0xE0, 0x05]
    static let e0TableHead = 2
    static let e0RecordHead = 7
    static let e0ActionOpcodeIndex = 3
    static let e0ActionLength = 14
    static let e0ActionHead: [UInt8] = [0xE0, 0x01, 0x00]
    static let e0Enabled: UInt8 = 0xF0
    static let e0Paused: UInt8 = 0x0F
    static let hoursPerDay = 24
    static let minutesPerHour = 60
    /// Day names in wire order with their repeat-mask bits.
    static let dayMasks: [(name: String, mask: UInt8)] = [
        ("mon", 0x02), ("tue", 0x04), ("wed", 0x08), ("thu", 0x10),
        ("fri", 0x20), ("sat", 0x40), ("sun", 0x80)
    ]
}

/// Every tunable of the LAN client. No defaults: the host supplies each value
/// (from its own config), so no literal lives at a call site.
public struct BriturnLANConfig: Codable, Equatable, Sendable {
    // Discovery (UDP).
    public var discoveryPort: UInt16
    public var discoveryProbe: String
    public var broadcastAddresses: [String]
    /// How long `discover()` collects replies.
    public var discoveryWindow: TimeInterval
    /// Probe is re-sent this often within the window (single datagrams get lost).
    public var discoveryReprobeInterval: TimeInterval
    /// Granularity of the receive loop.
    public var discoveryPollInterval: TimeInterval
    /// Receive buffer for one discovery datagram.
    public var discoveryReceiveBytes: Int
    // Control (TCP).
    public var tcpPort: UInt16
    public var exchangeAttempts: Int
    public var exchangeTimeout: TimeInterval
    /// Bytes read from a state reply (one receive).
    public var stateReceiveBytes: Int
    /// Cache-miss firmware read: keep it short so control is never stalled.
    public var firmwareReadAttempts: Int
    public var firmwareReadTimeout: TimeInterval
    /// The bulb acks asynchronously; reading back sooner returns the old state.
    public var readbackDelay: TimeInterval
    // Timers.
    public var timerConnectTimeout: TimeInterval
    public var timerReceiveTimeout: TimeInterval
    public var timerReadWindow: TimeInterval
    public var timerReceiveBytes: Int
    public var timerFrameGap: TimeInterval
    public var timerSettleDelay: TimeInterval
    public var scheduleReadAttempts: Int
    public var scheduleRetryGap: TimeInterval
    // Group fan-out: bulbs are cheap firmware, so cap simultaneous handshakes.
    public var groupChunkSize: Int
    public var groupRetryDelay: TimeInterval

    public init(
        discoveryPort: UInt16, discoveryProbe: String, broadcastAddresses: [String],
        discoveryWindow: TimeInterval, discoveryReprobeInterval: TimeInterval,
        discoveryPollInterval: TimeInterval, discoveryReceiveBytes: Int, tcpPort: UInt16, exchangeAttempts: Int,
        exchangeTimeout: TimeInterval, stateReceiveBytes: Int, firmwareReadAttempts: Int,
        firmwareReadTimeout: TimeInterval, readbackDelay: TimeInterval,
        timerConnectTimeout: TimeInterval, timerReceiveTimeout: TimeInterval,
        timerReadWindow: TimeInterval, timerReceiveBytes: Int, timerFrameGap: TimeInterval,
        timerSettleDelay: TimeInterval, scheduleReadAttempts: Int,
        scheduleRetryGap: TimeInterval, groupChunkSize: Int, groupRetryDelay: TimeInterval
    ) {
        self.discoveryPort = discoveryPort
        self.discoveryProbe = discoveryProbe
        self.broadcastAddresses = broadcastAddresses
        self.discoveryWindow = discoveryWindow
        self.discoveryReprobeInterval = discoveryReprobeInterval
        self.discoveryPollInterval = discoveryPollInterval
        self.discoveryReceiveBytes = discoveryReceiveBytes
        self.tcpPort = tcpPort
        self.exchangeAttempts = exchangeAttempts
        self.exchangeTimeout = exchangeTimeout
        self.stateReceiveBytes = stateReceiveBytes
        self.firmwareReadAttempts = firmwareReadAttempts
        self.firmwareReadTimeout = firmwareReadTimeout
        self.readbackDelay = readbackDelay
        self.timerConnectTimeout = timerConnectTimeout
        self.timerReceiveTimeout = timerReceiveTimeout
        self.timerReadWindow = timerReadWindow
        self.timerReceiveBytes = timerReceiveBytes
        self.timerFrameGap = timerFrameGap
        self.timerSettleDelay = timerSettleDelay
        self.scheduleReadAttempts = scheduleReadAttempts
        self.scheduleRetryGap = scheduleRetryGap
        self.groupChunkSize = groupChunkSize
        self.groupRetryDelay = groupRetryDelay
    }
}

/// A failure with the same text bridge.py puts in its `{"ok": false, "error": ...}` reply.
public struct BriturnLANError: Error, Equatable, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// One discovery reply: `ip,mac,module`.
public struct BriturnDiscovered: Equatable, Sendable {
    public let id: String
    public let mac: String
    public let ip: String
    public let version: String

    public init(id: String, mac: String, ip: String, version: String) {
        self.id = id
        self.mac = mac
        self.ip = ip
        self.version = version
    }
}

/// A parsed state frame (bridge `briturnstatus` reply).
public struct BriturnStatus: Equatable, Sendable {
    public let on: Bool
    public let rawPower: Int
    public let mode: Int
    public let w: Int
    public let cool: Int
    public let firmware: Int
    public let r: Int
    public let g: Int
    public let b: Int

    public init(on: Bool, rawPower: Int, mode: Int, w: Int, cool: Int, firmware: Int, r: Int, g: Int, b: Int) {
        self.on = on
        self.rawPower = rawPower
        self.mode = mode
        self.w = w
        self.cool = cool
        self.firmware = firmware
        self.r = r
        self.g = g
        self.b = b
    }
}

/// What `set` returns: packets sent and the readback (nil, with the reason, when it failed).
public struct BriturnSetResult: Equatable, Sendable {
    public let packets: Int
    public let status: BriturnStatus?
    public let statusError: String?

    public init(packets: Int, status: BriturnStatus?, statusError: String?) {
        self.packets = packets
        self.status = status
        self.statusError = statusError
    }
}

/// One member of a fan-out group.
public struct BriturnGroupMember: Equatable, Sendable {
    public let id: String
    public let ip: String
    public init(id: String, ip: String) {
        self.id = id
        self.ip = ip
    }
}
