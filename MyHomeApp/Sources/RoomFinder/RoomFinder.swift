import Foundation

/// The signal strengths (dBm) heard from one light during the scan window.
public struct RoomFinderReading: Equatable {
    public let lightID: String
    public let samples: [Int]

    public init(lightID: String, samples: [Int]) {
        self.lightID = lightID
        self.samples = samples
    }
}

/// What "My Room" concluded.
public enum RoomFinderOutcome: Equatable {
    /// One room is clearly the closest.
    case room(String)
    /// Two rooms are too close to call: the strongest first, then the runner-up.
    case choose([String])
    /// No light that belongs to a room was heard strongly enough.
    case none
}

/// The numbers the rule needs; the app reads them from its theme plist, the library holds none.
public struct RoomFinderRule: Equatable {
    /// The best room must beat the runner-up by at least this many dB to be chosen outright.
    public let marginDb: Double
    /// A room whose score is weaker than this counts as not heard.
    public let minimumDbm: Double
    /// A sample above this is not a reading (CoreBluetooth reports 127 for "unavailable"; real
    /// readings are negative), so it is dropped.
    public let ceilingDbm: Double

    public init(marginDb: Double, minimumDbm: Double, ceilingDbm: Double) {
        self.marginDb = marginDb
        self.minimumDbm = minimumDbm
        self.ceilingDbm = ceilingDbm
    }
}

public enum RoomFinder {
    /// Which room the phone is in, from the samples heard from each light and the room each light is in.
    ///
    /// Per light: the median of its valid samples (a median shrugs off the odd reflected or dropped
    /// advert that a mean would follow). Per room: the score of its strongest light, not a mean of
    /// its lights. A mean (or top-2 mean) would punish a room for having a light further from the
    /// phone and reward a room for how many lights it has, but the question is only "which room has
    /// a light closest to me", so a one-light closet and a six-light living room compete evenly.
    ///
    /// The best room must score at least `minimumDbm`, else the answer is `.none`. With one room heard
    /// it is that room (nothing else to confuse it with); otherwise the best room is chosen when it
    /// beats the runner-up (weak or not: a faint rival is still a rival) by `marginDb` or more, and
    /// the two are offered when it does not.
    /// Equal scores order by room id, so the answer never depends on dictionary order.
    /// Lights with no room, and rooms with no heard light, take no part.
    public static func find(readings: [RoomFinderReading], roomByLight: [String: String],
                            rule: RoomFinderRule) -> RoomFinderOutcome {
        var scores: [String: Double] = [:]
        for reading in readings {
            guard let room = roomByLight[reading.lightID],
                  let level = median(reading.samples.filter { Double($0) <= rule.ceilingDbm }) else { continue }
            scores[room] = max(scores[room] ?? -.infinity, level)
        }
        let heard = scores.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        guard let best = heard.first, best.value >= rule.minimumDbm else { return .none }
        guard heard.count > 1 else { return .room(best.key) }
        let runnerUp = heard[1]
        return best.value - runnerUp.value >= rule.marginDb ? .room(best.key) : .choose([best.key, runnerUp.key])
    }

    /// The middle value; the mean of the two middle values for an even count; nil for none.
    static func median(_ values: [Int]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? Double(sorted[mid]) : Double(sorted[mid - 1] + sorted[mid]) / 2
    }
}
