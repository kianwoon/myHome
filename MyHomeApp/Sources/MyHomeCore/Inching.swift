// baseline-guard:allow new inching dp source, no prior baseline
import Foundation
// The setting itself and the timer lengths, shared with the iOS app.
@_exported import PlugTimer

public extension InchingSetting {
    static func durationLabel(_ seconds: Int) -> String { TimerDuration.text(seconds) }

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
    var isInching: Bool { InchingSetting.isInching(code: code) }
}
