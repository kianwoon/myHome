import Foundation
import TuyaCloud

/// schededit and schedtoggle: change one timer group, then read it back to
/// prove the cloud applied it (bridge.py handle_schededit :3671,
/// handle_schedtoggle :3817).
extension NativeBridge {
    /// The group a schedule command addresses: the category-scoped list first,
    /// the full list when that omits it.
    private func locateGroup(_ target: (device: String, category: String, group: String)) async
        -> Result<TuyaTimerGroup, FailureReply> {
        for category in [Optional(target.category), nil] {
            switch await cloud({ try await $0.timerList(deviceId: target.device, category: category) }) {
            case .failed(_, let hint): return .failure(FailureReply(scheduleFailure(hint)))
            case .value(let entries):
                if let group = entries.flatMap(\.groups).first(where: { $0.id == target.group }) { return .success(group) }
            }
        }
        return .failure(FailureReply(Reply.failure(texts(.scheduleNotFound))))
    }

    /// The group as the cloud lists it now (category-scoped read).
    private func readBack(_ target: (device: String, category: String, group: String)) async
        -> Result<TuyaTimerGroup?, FailureReply> {
        switch await cloud({ try await $0.timerList(deviceId: target.device, category: target.category) }) {
        case .failed(_, let hint): return .failure(FailureReply(scheduleFailure(hint)))
        case .value(let entries): return .success(entries.flatMap(\.groups).first { $0.id == target.group })
        }
    }

    /// The observed `status` of every timer of a group (-1 where unreadable).
    private static func statuses(_ group: TuyaTimerGroup) -> [Int] {
        group.timers.map { $0.status.pythonInt ?? -1 }
    }

    // MARK: - schededit

    func handleSchedEdit(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        let target: (device: String, category: String, group: String)
        switch scheduleTarget(request) {
        case .failure(let failure): return failure.reply
        case .success(let found): target = found
        }
        var name: String?
        if let raw = request["name"], !raw.isNull {
            guard let text = raw.stringValue else { return Reply.failure(texts(.badName)) }
            name = text
        }
        var loops: String?
        if let raw = request["days"], !raw.isNull {
            guard let mask = Self.loopsMask(raw) else { return Reply.failure(texts(.daysInvalid)) }
            loops = mask
        }
        var clock: String?
        if let raw = request["time"], !raw.isNull {
            guard let text = Self.clockText(raw) else { return Reply.failure(texts(.timeInvalid)) }
            clock = text
        }
        var on: Bool?
        if let raw = request["on"], !raw.isNull {
            guard case .bool(let flag) = raw else { return Reply.failure(texts(.onInvalid)) }
            on = flag
        }
        if name == nil && loops == nil && clock == nil && on == nil { return Reply.failure(texts(.nothingToEdit)) }

        let group: TuyaTimerGroup
        switch await locateGroup(target) {
        case .failure(let failure): return failure.reply
        case .success(let found): group = found
        }
        guard let first = group.timers.first else { return Reply.failure(texts(.noInstructions)) }
        let device = entry(target.device)
        var instruct: [TuyaTimerInstruct] = []
        var expectedValue: TuyaJSON?
        for (index, timer) in group.timers.enumerated() {
            var functions: [TuyaTimerFunction] = []
            for (position, function) in timer.functions.enumerated() {
                var value = function.value
                if index == 0, position == 0, let on = on {
                    value = scheduleValue(declaration: specDeclaration(function.code, of: device), on: on)
                    expectedValue = value
                }
                functions.append(TuyaTimerFunction(code: function.code, value: value))
            }
            instruct.append(TuyaTimerInstruct(time: clock ?? timer.time, functions: functions))
        }
        let body = TuyaTimerBody(
            category: target.category, loops: loops ?? (first.loops.isEmpty ? config.bridge.scheduleDefaultLoops : first.loops),
            timeZone: timeZoneOffset(), aliasName: name ?? first.aliasName, instruct: instruct)
        if case .failed(_, let hint) = await cloud({
            try await $0.timerUpdate(deviceId: target.device, groupId: target.group, category: target.category, body: body)
        }) {
            return scheduleFailure(hint)
        }

        // The update can switch a disabled timer back on; editing must not change it.
        let original = Self.statusNumber(first.status)
        var current: TuyaTimerGroup?
        switch await readBack(target) {
        case .failure(let failure): return failure.reply
        case .success(let found): current = found
        }
        if let seen = current, Self.statuses(seen) != [original] {
            if case .failed(_, let hint) = await cloud({
                try await $0.timerStatusUpdate(deviceId: target.device, groupId: target.group,
                                               category: target.category, enabled: original != 0)
            }) {
                return scheduleFailure(hint)
            }
            switch await readBack(target) {
            case .failure(let failure): return failure.reply
            case .success(let found): current = found
            }
            guard let again = current, Self.statuses(again) == [original] else {
                return Reply.failure(texts(.editNotApplied))
            }
        }
        guard let applied = current, let timer = applied.timers.first else { return Reply.failure(texts(.editNotApplied)) }
        if let clock = clock, timer.time != clock { return Reply.failure(texts(.editNotApplied)) }
        if let loops = loops, timer.loops != loops { return Reply.failure(texts(.editNotApplied)) }
        if let name = name, timer.aliasName != name { return Reply.failure(texts(.editNotApplied)) }
        if let expected = expectedValue {
            guard let observed = timer.functions.first?.value, Self.valueMatches(observed, expected) else {
                return Reply.failure(texts(.editNotApplied))
            }
        }
        return Reply.ok()
    }

    /// The instruction value an ON / OFF edit writes for a dp of this type.
    func scheduleValue(declaration: TuyaJSONObject?, on: Bool) -> TuyaJSON {
        switch (declaration?["type"]?.scalarText ?? "").lowercased() {
        case "enum": return .string(on ? config.bridge.enumOnValue : config.bridge.enumOffValue)
        default: return .bool(on)
        }
    }

    /// Whether the value the cloud now holds is the one that was written.
    static func valueMatches(_ raw: TuyaJSON, _ expected: TuyaJSON) -> Bool {
        if case .bool(let wanted) = expected {
            switch raw {
            case .bool(let flag): return flag == wanted
            case .int, .double: return raw.isTruthy == wanted
            case .string(let text): return trueTexts.contains(text.trimmingCharacters(in: .whitespaces).lowercased()) == wanted
            default: return false
            }
        }
        if case .string(let lhs) = raw, case .string(let rhs) = expected {
            return lhs.trimmingCharacters(in: .whitespaces).lowercased() == rhs.trimmingCharacters(in: .whitespaces).lowercased()
        }
        return raw == expected
    }

    private static let trueTexts: Set<String> = ["1", "true", "on"]

    // MARK: - schedtoggle

    /// Enables or disables one group through the group-status call, then reads
    /// it back. (bridge.py first replays the group content with a status the
    /// App API drops; with the group's own days and name it is a no-op, so the
    /// status call is the whole change.)
    func handleSchedToggle(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        let target: (device: String, category: String, group: String)
        switch scheduleTarget(request) {
        case .failure(let failure): return failure.reply
        case .success(let found): target = found
        }
        guard case .bool(let enable)? = request["enable"] else { return Reply.failure(texts(.enableInvalid)) }
        switch await locateGroup(target) {
        case .failure(let failure): return failure.reply
        case .success: break
        }
        if case .failed(_, let hint) = await cloud({
            try await $0.timerStatusUpdate(deviceId: target.device, groupId: target.group,
                                           category: target.category, enabled: enable)
        }) {
            return scheduleFailure(hint)
        }
        let wanted = enable ? 1 : 0
        switch await readBack(target) {
        case .failure(let failure): return failure.reply
        case .success(let current):
            guard let seen = current, !seen.timers.isEmpty, Self.statuses(seen).allSatisfy({ $0 == wanted }) else {
                return Reply.failure(texts(.toggleNotApplied))
            }
            return Reply.ok()
        }
    }
}
