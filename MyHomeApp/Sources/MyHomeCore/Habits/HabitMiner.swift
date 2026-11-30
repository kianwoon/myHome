// baseline-guard:allow new source file, no prior baseline
// Finds sets of device commands the household repeats. A pure function of the
// command log, so it runs off the main actor and is tested with synthetic history.
//
//   1. Sessions: commands separated by less than `sessionGap` (and spanning at
//      most `maxSessionSpan`) are one "go".
//   2. Normalise a session: per device + capability the LAST command wins; a
//      power command that was undone inside the session (on ... off) is dropped.
//   3. For each time-of-day window, find action sets (apriori over the actions
//      that recur on enough days) done together on >= `minDays` distinct days.
//      Matching is by subset, so a one-off extra command inside a session does
//      not break the match.
//   4. Drop sets an existing scene already covers or the user dismissed.
import Foundation

public struct HabitAction: Equatable, Hashable, Sendable {
    /// A device id, or a scene-style group target.
    public let targetId: String
    public let command: DeviceCommand

    public init(targetId: String, command: DeviceCommand) {
        self.targetId = targetId
        self.command = command
    }

    /// Stable, process-independent text form (used for dismissed-set storage).
    public var key: String {
        let record = HabitCommandRecord(command)
        return [targetId, record.kind, record.number.map(String.init) ?? "", record.text ?? "",
                record.rgb.map { "\($0.red),\($0.green),\($0.blue)" } ?? ""].joined(separator: "\t")
    }
}

public enum HabitDayPattern: String, Codable, Equatable, Sendable {
    case weekdays, weekends, daily
}

public struct HabitTime: Equatable, Hashable, Sendable {
    public let hour: Int
    public let minute: Int

    public var minuteOfDay: Int { hour * Self.minutesPerHour + minute }
    // allow-hardcode: clock arithmetic.
    private static let minutesPerHour = 60
}

public struct HabitCandidate: Equatable, Identifiable, Sendable {
    /// In the order the user usually does them.
    public let actions: [HabitAction]
    /// Distinct days the whole set was done together.
    public let occurrences: Int
    public let typicalTime: HabitTime
    public let dayPattern: HabitDayPattern
    /// 0...1: of the days any of these devices were used at all, the share the whole set was done.
    public let confidence: Double

    /// Canonical, order-independent fingerprint (sorted action keys).
    public var fingerprint: [String] { actions.map(\.key).sorted() }
    public var id: String { fingerprint.joined(separator: "\n") }

    /// The same actions as (targetId, command) pairs, e.g. to build scene steps.
    public var steps: [(targetId: String, command: DeviceCommand)] { actions.map { ($0.targetId, $0.command) } }
}

public struct HabitMiner: Sendable {
    public var config: HabitConfig

    public init(config: HabitConfig = .fromDefaults()) {
        self.config = config
    }

    // MARK: Sessions

    struct TimedAction: Equatable {
        let action: HabitAction
        let time: Date
    }

    struct Session {
        let day: Date
        let actions: [TimedAction]
        var items: Set<HabitAction> { Set(actions.map(\.action)) }
        var minuteOfDay = 0
    }

    func sessions(from entries: [LoggedCommand]) -> [Session] {
        let sorted = entries.filter { $0.command != nil }.sorted { $0.timestamp < $1.timestamp }
        var groups: [[LoggedCommand]] = []
        for entry in sorted {
            if let last = groups.last?.last, let first = groups.last?.first,
               entry.timestamp.timeIntervalSince(last.timestamp) <= config.sessionGap,
               entry.timestamp.timeIntervalSince(first.timestamp) <= config.maxSessionSpan {
                groups[groups.count - 1].append(entry)
            } else {
                groups.append([entry])
            }
        }
        return groups.compactMap(normalized)
    }

    private func normalized(_ group: [LoggedCommand]) -> Session? {
        struct Slot: Hashable { let target: String; let capability: SemanticCapability }
        var lastIndex: [Slot: Int] = [:]
        var powerValues: [String: [Bool]] = [:]
        for (index, entry) in group.enumerated() {
            guard let command = entry.command else { continue }
            lastIndex[Slot(target: entry.deviceId, capability: command.capability)] = index
            if case .power(let on) = command { powerValues[entry.deviceId, default: []].append(on) }
        }
        let kept = lastIndex.filter { slot, _ in
            guard slot.capability == .power, let values = powerValues[slot.target], values.count > 1 else { return true }
            return values.first == values.last
        }
        let actions = kept.values.sorted().compactMap { index -> TimedAction? in
            guard let command = group[index].command else { return nil }
            return TimedAction(action: HabitAction(targetId: group[index].deviceId, command: command), time: group[index].timestamp)
        }
        guard let first = actions.map(\.time).min() else { return nil }
        var session = Session(day: config.calendar.startOfDay(for: first), actions: actions)
        session.minuteOfDay = minuteOfDay(first)
        return session
    }

    private func minuteOfDay(_ date: Date) -> Int {
        let parts = config.calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * HabitMinerConstants.minutesPerHour + (parts.minute ?? 0)
    }

    // MARK: Mining

    /// `existingSceneSets`: the (targetId, command) steps of each saved scene.
    /// `dismissed`: fingerprints (`HabitCandidate.fingerprint`) the user rejected.
    public func mine(_ entries: [LoggedCommand], existingSceneSets: [[(String, DeviceCommand)]] = [],
                     dismissed: [[String]] = []) -> [HabitCandidate] {
        let all = sessions(from: entries)
        guard !all.isEmpty else { return [] }

        var best: [Set<HabitAction>: HabitCandidate] = [:]
        for anchor in anchors(of: all) {
            let window = all.filter { abs($0.minuteOfDay - anchor) * 2 <= config.timeWindowMinutes }
            for items in closedFrequentSets(in: window) {
                guard let candidate = candidate(for: items, windowSessions: window, allSessions: all) else { continue }
                if let known = best[items], known.occurrences >= candidate.occurrences { continue }
                best[items] = candidate
            }
        }

        let covered = existingSceneSets.map { Set($0.map { HabitAction(targetId: $0.0, command: $0.1) }) }
        let dismissedSets = dismissed.map { Set($0) }
        let ordered = Array(best.values).sorted(by: Self.better)
        let kept = ordered.filter { candidate in
            let items = Set(candidate.actions)
            guard candidate.confidence >= config.minConfidence else { return false }
            if covered.contains(where: { items.isSubset(of: $0) }) { return false }
            let keys = Set(candidate.fingerprint)
            if dismissedSets.contains(where: { keys.isSubset(of: $0) }) { return false }
            // A smaller set is redundant when a larger one holds it almost as often.
            return !ordered.contains { other in
                let otherItems = Set(other.actions)
                return otherItems.count > items.count && items.isSubset(of: otherItems)
                    && Double(other.occurrences) >= config.supersetRatio * Double(candidate.occurrences)
            }
        }
        return kept
    }

    private static func better(_ lhs: HabitCandidate, _ rhs: HabitCandidate) -> Bool {
        if lhs.occurrences != rhs.occurrences { return lhs.occurrences > rhs.occurrences }
        if lhs.actions.count != rhs.actions.count { return lhs.actions.count > rhs.actions.count }
        return lhs.id < rhs.id
    }

    /// Window centres: session start times snapped to a quarter window, so a
    /// routine that drifts a little is still caught whole by some window.
    private func anchors(of sessions: [Session]) -> [Int] {
        let step = max(config.timeWindowMinutes / HabitMinerConstants.anchorsPerWindow, 1)
        return Set(sessions.map { ($0.minuteOfDay / step) * step }).sorted()
    }

    /// Frequent action sets of size >= minimumActions whose support is not
    /// matched by a larger set (closed sets), found level by level.
    private func closedFrequentSets(in window: [Session]) -> [Set<HabitAction>] {
        var daysPerItem: [HabitAction: Set<Date>] = [:]
        for session in window {
            for item in session.items { daysPerItem[item, default: []].insert(session.day) }
        }
        let frequent = daysPerItem.filter { $0.value.count >= config.minDays }.keys.sorted { $0.key < $1.key }
        guard frequent.count >= HabitConfig.minimumActions else { return [] }
        let frequentSet = Set(frequent)
        let reduced = window.map { (day: $0.day, items: $0.items.intersection(frequentSet)) }

        func support(_ set: Set<HabitAction>) -> Int {
            Set(reduced.filter { set.isSubset(of: $0.items) }.map(\.day)).count
        }

        var level: [Set<HabitAction>: Int] = Dictionary(uniqueKeysWithValues: frequent.map { (Set([$0]), daysPerItem[$0]?.count ?? 0) })
        var closed: [Set<HabitAction>] = []
        var size = 1
        while !level.isEmpty {
            var next: [Set<HabitAction>: Int] = [:]
            if size < config.maxActions {
                for (set, _) in level {
                    let top = set.map(\.key).max() ?? ""
                    for item in frequent where item.key > top {
                        let grown = set.union([item])
                        if next[grown] != nil { continue }
                        let count = support(grown)
                        if count >= config.minDays { next[grown] = count }
                    }
                }
            }
            if size >= HabitConfig.minimumActions {
                for (set, count) in level where !next.contains(where: { $0.value == count && set.isSubset(of: $0.key) }) {
                    closed.append(set)
                }
            }
            level = next
            size += 1
        }
        return closed
    }

    private func candidate(for items: Set<HabitAction>, windowSessions: [Session], allSessions: [Session]) -> HabitCandidate? {
        let supporting = windowSessions.filter { items.isSubset(of: $0.items) }
        let days = Set(supporting.map(\.day))
        guard days.count >= config.minDays, items.count >= HabitConfig.minimumActions else { return nil }

        // Usual order: mean position of each action across the supporting sessions.
        var rankSum: [HabitAction: Int] = [:]
        var starts: [Int] = []
        for session in supporting {
            let present = session.actions.filter { items.contains($0.action) }
            for (rank, timed) in present.enumerated() { rankSum[timed.action, default: 0] += rank }
            if let first = present.map(\.time).min() { starts.append(minuteOfDay(first)) }
        }
        let ordered = items.sorted {
            let (left, right) = (rankSum[$0] ?? 0, rankSum[$1] ?? 0)
            return left != right ? left < right : $0.key < $1.key
        }

        let usedDays = Set(allSessions.filter { !items.isDisjoint(with: $0.items) }.map(\.day))
        let confidence = usedDays.isEmpty ? 0 : min(Double(days.count) / Double(usedDays.count), 1)
        let median = starts.sorted()[starts.count / 2]
        return HabitCandidate(actions: ordered, occurrences: days.count,
                              typicalTime: HabitTime(hour: median / HabitMinerConstants.minutesPerHour,
                                                     minute: median % HabitMinerConstants.minutesPerHour),
                              dayPattern: pattern(of: days), confidence: confidence)
    }

    private func pattern(of days: Set<Date>) -> HabitDayPattern {
        let weekend = days.filter { HabitMinerConstants.weekendWeekdays.contains(config.calendar.component(.weekday, from: $0)) }
        if weekend.isEmpty { return .weekdays }
        return weekend.count == days.count ? .weekends : .daily
    }
}

enum HabitMinerConstants {
    // allow-hardcode: clock arithmetic and the Gregorian weekday numbering (1 = Sunday, 7 = Saturday).
    static let minutesPerHour = 60
    static let weekendWeekdays: Set<Int> = [1, 7]
    /// Time windows are centred every window/anchorsPerWindow minutes.
    static let anchorsPerWindow = 4
}
