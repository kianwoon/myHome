import Foundation

/// Where a "was" value came from.
public enum WasSource: Sendable, Equatable {
    /// This app read it itself (LAN, cloud or Bluetooth), at the given time.
    case ourRead
    /// The cloud kept it from the device's last report; the time is `dpMaxTime`, the time of the
    /// device's last report of any value.
    case lastReport
}

/// What an app may claim about a device's power (R4/R5): a confirmed live value, a value it
/// once had, or nothing. An unconfirmed value is never shown as a plain On or Off.
public enum PowerKnowledge: Sendable, Equatable {
    case live(Bool, via: ReachPath)
    case was(Bool, at: Date, source: WasSource)
    case unknown
}

/// How a device's power control is drawn.
public enum ControlStyle: Sendable, Equatable {
    /// One switch: only while the value is live.
    case toggle
    /// Separate Turn on and Turn off buttons: a blind toggle could switch a heater the wrong way.
    case onOffButtons
}

/// What tapping the device's tile does.
public enum TileTapAction: Sendable, Equatable {
    case toggle
    case openDetails
}

extension PowerKnowledge {
    public var isLive: Bool {
        if case .live = self { return true }
        return false
    }

    /// Switch while live, On/Off buttons otherwise (R4).
    public var controlStyle: ControlStyle { isLive ? .toggle : .onOffButtons }

    /// A tile tap toggles only a live value; otherwise it opens the page or panel (R4).
    public var tileTapAction: TileTapAction { isLive ? .toggle : .openDetails }

    /// Only a live on counts as on. A stale "on" never does.
    public var countsAsOn: Bool {
        if case .live(true, _) = self { return true }
        return false
    }

    /// A value that is not live is not counted as off either: "1 unknown", not "0 of 1 on".
    public var countsAsUnknown: Bool { !isLive }
}

/// What the app knows about the device's power now. In this order (first match wins):
/// 1. a value this app read over LAN or Bluetooth within its fresh window: live (it beats the
///    cloud's kept value);
/// 2. the cloud online (the state is ready): the cloud's value is live. A running probe does not
///    hide this, so a live switch does not flicker while checking;
/// 3. otherwise the newest value we ever had, as "was": our own read, or the cloud's kept value
///    at its last report (ties go to our own read). A stale cloud "on" while the cloud is
///    offline is a "was", never live: this is the Dining Fan bug;
/// 4. unknown.
/// A write that went out but was never confirmed (`unconfirmedWriteAt`) discards every value
/// older than that write: the device may have changed, so it reads as unknown.
public func powerKnowledge(_ facts: ReachFacts, now: Date, settings: ReachSettings) -> PowerKnowledge {
    var quiet = facts
    quiet.probing = false
    let base = state(quiet, now: now, settings: settings)

    func newerThanWrite(_ date: Date) -> Bool {
        guard let write = facts.unconfirmedWriteAt else { return true }
        return date > write
    }

    var ownValue: (power: Bool, at: Date, via: ReachPath)?
    if let read = facts.ourRead, let power = read.power, newerThanWrite(read.at) {
        ownValue = (power, read.at, read.via)
    }

    if let own = ownValue {
        let age = now.timeIntervalSince(own.at)
        switch own.via {
        case .lan where age <= settings.lanFreshSeconds: return .live(own.power, via: .lan)
        case .bluetooth where age <= settings.bluetoothValueFreshSeconds: return .live(own.power, via: .bluetooth)
        default: break
        }
    }

    if base.isReady, facts.cloudOnline == true, let kept = facts.cloudKeptPower {
        var current = true
        if let write = facts.unconfirmedWriteAt { current = (facts.cloudLastReport ?? .distantPast) > write }
        if current { return .live(kept, via: .cloud) }
    }

    var best: PowerKnowledge = .unknown
    var bestAt = Date.distantPast
    if let own = ownValue {
        best = .was(own.power, at: own.at, source: .ourRead)
        bestAt = own.at
    }
    if let kept = facts.cloudKeptPower, let reported = facts.cloudLastReport, newerThanWrite(reported), reported > bestAt {
        best = .was(kept, at: reported, source: .lastReport)
    }
    return best
}

/// A device's state and power knowledge together, computed once from the same facts and clock.
public struct ReachAssessment: Sendable, Equatable {
    public let state: ReachState
    public let power: PowerKnowledge

    public init(_ facts: ReachFacts, now: Date, settings: ReachSettings) {
        state = HomeReach.state(facts, now: now, settings: settings)
        power = powerKnowledge(facts, now: now, settings: settings)
    }
}
