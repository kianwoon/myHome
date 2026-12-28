import Foundation

extension DeviceStore {
    /// One timer of a Briturn light's own table.
    public struct BriturnTimer: Identifiable, Equatable, Codable {
        public var id: UUID
        public var time: String        // "HH:MM"
        public var days: [String]      // mon..sun, empty = not set
        public var action: String      // "on" | "off" | "colour"
        public var r: Int
        public var g: Int
        public var b: Int
        /// Stored but not running. A light that holds one is `briturnTimersReadOnly`.
        public private(set) var paused = false

        /// A timer of a `briturntimers` reply; nil for an empty slot.
        init?(reply entry: [String: Any]) {
            let paused = entry["paused"] as? Bool == true
            guard let time = entry["time"] as? String, let action = entry["action"] as? String,
                  entry["active"] as? Bool == true || paused else { return nil }
            self.init(time: time, days: entry["days"] as? [String] ?? [], action: action,
                      r: entry["r"] as? Int ?? 0, g: entry["g"] as? Int ?? 0, b: entry["b"] as? Int ?? 0)
            self.paused = paused
        }

        public init(id: UUID = UUID(), time: String, days: [String],
                    action: String, r: Int = 0, g: Int = 0, b: Int = 0) {
            self.id = id
            self.time = time
            self.days = days
            self.action = action
            self.r = r
            self.g = g
            self.b = b
        }
    }
}
