import Foundation

/// The non-secret part of what the Briturn cloud last reported: the light list and each light's
/// last good state, so an app can paint them at launch before a fresh read lands. Holds no
/// session, token, password or key: `BriturnCloudDevice` is ids, MAC, name, online flag,
/// function names and group name; a state is plain power/colour/level readings.
public struct BriturnSnapshot: Codable, Equatable {
    /// `BriturnState` mirrored as Codable (the wire type itself is not persisted directly).
    public struct Reading: Codable, Equatable {
        public let on: Bool
        public let rawPower: Int
        public let mode: Int
        public let r: Int
        public let g: Int
        public let b: Int
        public let w: Int
        public let cool: Int
        public let firmware: Int

        public init(_ state: BriturnState) {
            on = state.on
            rawPower = state.rawPower
            mode = state.mode
            r = state.r
            g = state.g
            b = state.b
            w = state.w
            cool = state.cool
            firmware = state.firmware
        }

        public var state: BriturnState {
            BriturnState(on: on, rawPower: rawPower, mode: mode, r: r, g: g, b: b, w: w, cool: cool, firmware: firmware)
        }
    }

    public struct Light: Codable, Equatable {
        public let device: BriturnCloudDevice
        /// Last good cloud reading; nil when the light never reported one.
        public let reading: Reading?
        /// When the app last got a reading from this light (cloud or Bluetooth); nil when it never
        /// did, and for a cache written before this was recorded.
        public let seenAt: Date?

        public init(device: BriturnCloudDevice, reading: Reading?, seenAt: Date? = nil) {
            self.device = device
            self.reading = reading
            self.seenAt = seenAt
        }
    }

    /// When the readings were last refreshed from the cloud.
    public let savedAt: Date
    public let lights: [Light]

    public init(savedAt: Date, lights: [Light]) {
        self.savedAt = savedAt
        self.lights = lights
    }

    /// Builds a snapshot from the current devices and the cloud readings keyed by canonical id.
    /// Readings of lights no longer in `devices` are dropped.
    public init(savedAt: Date, devices: [BriturnCloudDevice], readings: [String: BriturnState],
                seen: [String: Date] = [:]) {
        self.init(savedAt: savedAt, lights: devices.map { device in
            Light(device: device, reading: readings[device.canonicalID].map(Reading.init),
                  seenAt: seen[device.canonicalID])
        })
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }

    /// Nil for data that does not decode (a corrupt or older-format cache is simply not used).
    public static func decode(_ data: Data) -> BriturnSnapshot? {
        try? JSONDecoder().decode(BriturnSnapshot.self, from: data)
    }
}
