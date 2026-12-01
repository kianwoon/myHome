// baseline-guard:allow new inching dp source, no prior baseline
import Foundation

/// Tuya "inching" (switch_inching): the plug turns itself off N seconds after
/// every turn-on. Declared as a String dp holding base64 of 3 bytes per
/// channel: byte 0 = enabled (1/0), bytes 1-2 = big-endian seconds. Bytes
/// beyond the first channel (multi-gang plugs) are kept untouched on encode.
public struct InchingSetting: Equatable {
    public static let maxSeconds = 65535
    private static let channelBytes = 3

    public var enabled: Bool
    public var seconds: Int
    /// Bytes after the first channel, preserved verbatim.
    private let trailing: [UInt8]

    public init(enabled: Bool, seconds: Int) {
        self.enabled = enabled
        self.seconds = seconds
        trailing = []
    }

    public init?(base64: String) {
        guard let data = Data(base64Encoded: base64), data.count >= Self.channelBytes else { return nil }
        let bytes = [UInt8](data)
        enabled = bytes[0] != 0
        seconds = Int(bytes[1]) << 8 | Int(bytes[2])
        trailing = Array(bytes.dropFirst(Self.channelBytes))
    }

    public var base64: String {
        let clamped = min(max(seconds, 0), Self.maxSeconds)
        let head: [UInt8] = [enabled ? 1 : 0, UInt8(clamped >> 8), UInt8(clamped & 0xFF)]
        return Data(head + trailing).base64EncodedString()
    }
}

public extension InchingSetting {
    /// Compact duration text shared by the countdown and inching menus
    /// ("43 min", "1h 5m", "30 s").
    static func durationLabel(_ seconds: Int) -> String {
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        if minutes > 0 { return "\(minutes) min" }
        return "\(seconds) s"
    }

    /// Seconds until the plug switches itself off. The plug does not report
    /// this, so it is derived from when we saw it turn on. nil when the plug
    /// is off, inching is disabled, or the turn-on moment was never observed.
    func secondsLeft(poweredOnAt: Date?, now: Date, isOn: Bool) -> Int? {
        guard isOn, enabled, let poweredOnAt else { return nil }
        let elapsed = Int(now.timeIntervalSince(poweredOnAt))
        return max(0, seconds - elapsed)
    }

    /// Caption under the duration menu; nil when nothing is pending.
    func timeLeftText(poweredOnAt: Date?, now: Date, isOn: Bool) -> String? {
        guard isOn, enabled else { return nil }
        guard let left = secondsLeft(poweredOnAt: poweredOnAt, now: now, isOn: isOn) else {
            return "Turns off within \(Self.durationLabel(seconds))"
        }
        return left > 0 ? "Turns off in \(Self.durationLabel(left))" : "Turns off any moment"
    }

    /// All-DPS detail row, e.g. "On · 43 min · 38 min left".
    func detailText(poweredOnAt: Date?, now: Date, isOn: Bool) -> String {
        var text = "\(enabled ? "On" : "Off") · \(Self.durationLabel(seconds))"
        if let left = secondsLeft(poweredOnAt: poweredOnAt, now: now, isOn: isOn) {
            text += " · \(Self.durationLabel(left)) left"
        }
        return text
    }
}

/// Remembers when each device's power dp went from off to on. A first
/// observation never records (the previous state is unknown); going off clears.
public struct PowerOnTracker {
    public private(set) var poweredOnAt: [String: Date] = [:]
    private var lastKnown: [String: Bool] = [:]
    private var lastLookupAt: [String: Date] = [:]

    public init() {}

    /// Records a turn-on time learned elsewhere (the cloud dp log). Only
    /// applies while the plug is known to be on and no time is recorded, so an
    /// observed turn-on is never overridden.
    public mutating func seed(_ id: String, at: Date) {
        guard lastKnown[id] == true, poweredOnAt[id] == nil else { return }
        poweredOnAt[id] = at
    }

    /// Throttle for the cloud lookup: true (and starts the interval) when no
    /// lookup for this device ran within `minInterval`.
    public mutating func claimLookup(_ id: String, now: Date = Date(), minInterval: TimeInterval) -> Bool {
        if let last = lastLookupAt[id], now.timeIntervalSince(last) < minInterval { return false }
        lastLookupAt[id] = now
        return true
    }

    public mutating func observe(_ id: String, isOn: Bool, now: Date = Date()) {
        let previous = lastKnown[id]
        lastKnown[id] = isOn
        if isOn {
            if previous == false { poweredOnAt[id] = now }
        } else {
            poweredOnAt[id] = nil
            lastLookupAt[id] = nil
        }
    }
}

public extension Capability {
    var isInching: Bool { code.lowercased() == "switch_inching" }
}
