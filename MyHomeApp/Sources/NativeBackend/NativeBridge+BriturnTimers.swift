import BriturnLAN
import Foundation
import TuyaCloud

/// The on-bulb schedules of Briturn lights: read, replace, and replace for a
/// whole group (bridge.py handle_briturntimers :1790, handle_briturntimerset
/// :1879, handle_briturntimersetgroup :1919).
extension NativeBridge {
    /// One timer slot as the reply lists it. An empty slot carries only its
    /// `active` flag, `time`, `days` and `action`; a stored one adds `paused`
    /// (E0 table only) and the colour.
    static func slotReply(_ slot: BriturnTimerSlot) -> TuyaJSON {
        guard slot.time != nil || slot.action != nil else {
            return .pairs([("active", .bool(false)), ("time", .null), ("days", .array([])), ("action", .null)])
        }
        var pairs: [(String, TuyaJSON)] = [("active", .bool(slot.active))]
        if let paused = slot.paused { pairs.append(("paused", .bool(paused))) }
        pairs += [("time", .text(slot.time)), ("days", .strings(slot.days)), ("action", .text(slot.action)),
                  ("r", slot.r.map { .int($0) } ?? .null), ("g", slot.g.map { .int($0) } ?? .null),
                  ("b", slot.b.map { .int($0) } ?? .null)]
        return .pairs(pairs)
    }

    /// `{ok, timers}`, plus `format` and `readonly` for the E0 table, and one `handles` entry per timer
    /// for `briturntimerchange`.
    static func timersReply(_ result: BriturnTimersResult) -> TuyaJSONObject { Reply.ok(timerPairs(result)) }

    private static func timerPairs(_ result: BriturnTimersResult) -> [(String, TuyaJSON)] {
        var pairs: [(String, TuyaJSON)] = [("timers", .array(result.timers.map(slotReply)))]
        if !result.handles.isEmpty { pairs.append(("handles", .strings(result.handles))) }
        if result.format == .e0 {
            pairs += [("format", .string(result.format.rawValue)), ("readonly", .bool(result.readonly))]
        }
        return pairs
    }

    /// The `timers` request list as schedule entries; anything that is not an object is an empty slot.
    static func timerEntries(_ list: [TuyaJSON]) -> [BriturnTimerEntry] {
        list.map { item in
            guard let object = item.objectValue else { return BriturnTimerEntry() }
            return BriturnTimerEntry(
                time: object.string("time"),
                days: object["days"]?.arrayValue?.map { $0.scalarText ?? "" },
                action: object["action"].flatMap { $0.isNull ? nil : $0.scalarText },
                r: object["r"]?.intValue, g: object["g"]?.intValue, b: object["b"]?.intValue)
        }
    }

    // MARK: - briturntimers

    func handleBriturnTimers(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        let target: (id: String, ip: String)
        switch briturnTarget(request) {
        case .failure(let failure): return failure.reply
        case .success(let found): target = found
        }
        do {
            return Self.timersReply(try await deps.briturn.timers(ip: target.ip))
        } catch {
            return briturnFailure(error)
        }
    }

    // MARK: - briturntimerchange

    /// Changes the one timer named by `handle`: `remove`, `enable`, or `hour` + `minute` + `days`
    /// (Monday = 0) with an optional `on`. Replies with the new `handle`, or the `reason` it failed.
    func handleBriturnTimerChange(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        let target: (id: String, ip: String)
        switch briturnTarget(request) {
        case .failure(let failure): return failure.reply
        case .success(let found): target = found
        }
        do {
            let handle = try await deps.briturn.changeTimer(
                id: target.id, ip: target.ip, handle: request.string("handle") ?? "", Self.timerChange(request))
            return Reply.ok([("handle", .string(handle))])
        } catch {
            return Self.timerChangeFailure(error)
        }
    }

    /// With the light's earlier timers when they could not be put back.
    static func timerChangeFailure(_ error: Error) -> TuyaJSONObject {
        let held = (error as? BriturnTimersNotRestored).map { timerPairs($0.held) } ?? []
        return Reply.failure(error.localizedDescription, [("reason", .string(BriturnTimerFailure(error).rawValue))] + held)
    }

    static func timerChange(_ request: TuyaJSONObject) throws -> BriturnTimerChange {
        if request["remove"]?.boolValue == true { return .removed }
        if let enable = request["enable"]?.boolValue { return .enabled(enable) }
        guard let hour = request["hour"]?.intValue, let minute = request["minute"]?.intValue,
              let days = request["days"]?.arrayValue else { throw BriturnLANError("unknown timer change") }
        return .edited(hour: hour, minute: minute, weekdays: Set(days.compactMap(\.intValue)),
                       on: request["on"]?.boolValue)
    }

    // MARK: - briturntimerset

    func handleBriturnTimerSet(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        let target: (id: String, ip: String)
        switch briturnTarget(request) {
        case .failure(let failure): return failure.reply
        case .success(let found): target = found
        }
        guard case .array(let list)? = request["timers"] else { return Reply.failure(texts(.briturnTimersList)) }
        return await writeTimers(ip: target.ip, list: list)
    }

    /// Replaces all slots of one light and returns the re-read schedule.
    func writeTimers(ip: String, list: [TuyaJSON]) async -> TuyaJSONObject {
        do {
            return Self.timersReply(try await deps.briturn.setTimers(ip: ip, Self.timerEntries(list)))
        } catch {
            return briturnFailure(error)
        }
    }

    // MARK: - briturntimersetgroup

    /// The same schedule for every light of a group; each light's own reply is kept.
    func handleBriturnTimerSetGroup(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        guard let raw = request.string("group"),
              case let group = raw.trimmingCharacters(in: .whitespacesAndNewlines), !group.isEmpty else {
            return Reply.failure(texts(.briturnGroupRequired))
        }
        guard case .array(let list)? = request["timers"] else { return Reply.failure(texts(.briturnTimersRequired)) }
        let members = briturnMembers(group: group)
        let collected = RepliesByID()
        _ = await deps.briturn.fanOut(members: members) { member in
            let reply = await self.writeTimers(ip: member.ip, list: list)
            collected.set(member.id, reply)
            return Reply.isOK(reply)
        }
        var results = TuyaJSONObject()
        var applied = 0
        for member in members {
            guard let reply = collected.reply(member.id) else { continue }
            results[member.id] = .object(reply)
            if Reply.isOK(reply) { applied += 1 }
        }
        return Reply.ok([("group", .string(group)), ("members", .int(members.count)),
                         ("applied", .int(applied)), ("results", .object(results))])
    }
}

/// Per-member replies collected from concurrent group work.
final class RepliesByID: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String: TuyaJSONObject] = [:]

    func set(_ id: String, _ reply: TuyaJSONObject) {
        lock.lock(); replies[id] = reply; lock.unlock()
    }

    func reply(_ id: String) -> TuyaJSONObject? {
        lock.lock(); defer { lock.unlock() }
        return replies[id]
    }
}
