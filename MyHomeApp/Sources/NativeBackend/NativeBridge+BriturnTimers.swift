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

    /// `{ok, timers}`, plus `format` and `readonly` for the E0 table.
    static func timersReply(_ result: BriturnTimersResult) -> TuyaJSONObject {
        var pairs: [(String, TuyaJSON)] = [("timers", .array(result.timers.map(slotReply)))]
        if result.format == .e0 {
            pairs += [("format", .string(result.format.rawValue)), ("readonly", .bool(result.readonly))]
        }
        return Reply.ok(pairs)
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
