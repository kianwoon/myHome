import Foundation
import TuyaCloud

/// schedules, schedadd, scheddel: the cloud timer groups of a device, listed
/// flat and created / deleted under the app's own category
/// (bridge.py handle_schedules :3442, handle_schedadd :3465, handle_scheddel :3523).
extension NativeBridge {
    // MARK: - Shared

    /// A failed timer call (bridge.py `_primary_error`): no usable IoT Core
    /// credentials is the uniform cloud failure, an IoT Core exception reads as a
    /// cloud request failure, and anything else is the one schedule error, each
    /// with the sign-in hint when there is one.
    func scheduleFailure(_ failure: RemoteFailure) -> TuyaJSONObject {
        switch failure.cause {
        case .noIoT(let detail):
            return cloudFailureReply(detail)
        case .iot(let iot):
            if case .exception(let detail) = iot.kind {
                return Reply.failure(texts(.cloudRequestFailed) + detail, hint: failure.hint)
            }
        case .appAPI:
            break
        }
        return Reply.failure(texts(.scheduleRequestFailed), hint: failure.hint)
    }

    /// The spec declaration of a timer function. The App API keys functions by
    /// dp id; a declaration is also found by its code name.
    func specDeclaration(_ key: String, of device: RosterEntry?) -> TuyaJSONObject? {
        guard let spec = device?.raw["spec"]?.objectValue else { return nil }
        if let byId = spec[key]?.objectValue { return byId }
        return spec.members.compactMap(\.value.objectValue).first { $0["code"]?.stringValue == key }
    }

    /// `(offset, tz)` of the host zone for a timer body: "+HH:MM".
    func timeZoneOffset() -> String {
        TuyaScheduleClock.offset(seconds: deps.timeZone().secondsFromGMT(for: deps.now()))
    }

    /// `HH:MM` text of a request, or nil when it is not a valid clock time.
    static func clockText(_ value: TuyaJSON?) -> String? {
        guard case .string(let text)? = value, text.count == 5,
              let parts = TuyaScheduleClock.parse(text), TuyaScheduleClock.format(hour: parts.hour, minute: parts.minute) == text
        else { return nil }
        return text
    }

    /// Seven weekday flags (Monday first) as a loops mask, or nil when not a 7-entry list.
    static func loopsMask(_ value: TuyaJSON?) -> String? {
        guard case .array(let days)? = value, days.count == TuyaRepeatDays.count else { return nil }
        return days.map { $0.isTruthy ? "1" : "0" }.joined()
    }

    /// The device, category and group a schedule command addresses.
    func scheduleTarget(_ request: TuyaJSONObject) -> Result<(device: String, category: String, group: String), FailureReply> {
        guard let id = request.string("id"), entry(id) != nil else {
            return .failure(FailureReply(Reply.failure(texts(.unknownDevice))))
        }
        guard let category = request.string("category"), !category.isEmpty else {
            return .failure(FailureReply(Reply.failure(texts(.missingCategory))))
        }
        switch request["group_id"] {
        case nil, .null?, .array?, .object?: return .failure(FailureReply(Reply.failure(texts(.missingGroupId))))
        case let value?: return .success((id, category, value.scalarText ?? ""))
        }
    }

    // MARK: - schedules

    /// All timer groups of one device, flattened across categories.
    func handleSchedules(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        guard let id = request.string("id"), let device = entry(id) else {
            return Reply.failure(texts(.unknownDevice))
        }
        switch await timerList(id, category: nil) {
        case .failed(let failure):
            return scheduleFailure(failure)
        case .value(let entries, let via):
            return Reply.ok([("schedules", .array(flatten(entries, device: device))), ("source", .string(via))])
        }
    }

    /// One reply item per timer; a group without timers is one item of its id alone.
    func flatten(_ entries: [TuyaTimerEntry], device: RosterEntry?) -> [TuyaJSON] {
        var items: [TuyaJSON] = []
        for entry in entries {
            for group in entry.groups {
                if group.timers.isEmpty {
                    items.append(scheduleItem(category: entry.categoryName, group: group, timer: nil, device: device))
                }
                for timer in group.timers {
                    items.append(scheduleItem(category: entry.categoryName, group: group, timer: timer, device: device))
                }
            }
        }
        return items
    }

    private func scheduleItem(category: String, group: TuyaTimerGroup, timer: TuyaTimer?, device: RosterEntry?) -> TuyaJSON {
        let function = timer?.functions.first
        let code = function?.code ?? ""
        let status = timer.map { Self.statusNumber($0.status) } ?? 0
        return .pairs([
            ("group_id", .string(group.id)),
            ("category", .string(category)),
            ("alias_name", .string(timer?.aliasName ?? "")),
            ("loops", .string(timer?.loops ?? "")),
            ("time", .string(timer?.time ?? "")),
            ("code", .string(code)),
            ("value", function?.value ?? .null),
            ("action", .string(scheduleAction(function?.value, declared: declaredType(code, device)))),
            ("status", .int(status)),
            ("ours", .bool(category == config.bridge.scheduleCategory))
        ])
    }

    private func declaredType(_ code: String, _ device: RosterEntry?) -> String {
        (specDeclaration(code, of: device)?["type"]?.scalarText ?? "").lowercased()
    }

    /// Python `int(status)`, or 1 / 0 by truthiness when it is not a number.
    static func statusNumber(_ status: TuyaJSON) -> Int {
        status.pythonInt ?? (status.isTruthy ? 1 : 0)
    }

    private static let trueTexts: Set<String> = ["1", "true", "on"]
    private static let falseTexts: Set<String> = ["0", "false", "off"]
    private static let onWord = "ON"
    private static let offWord = "OFF"

    /// The action as words. A spec Boolean code gives ON / OFF, a spec Enum code
    /// the enum value capitalised; without a spec the value's own type decides.
    func scheduleAction(_ raw: TuyaJSON?, declared: String) -> String {
        if case .bool(let flag)? = raw { return flag ? Self.onWord : Self.offWord }
        let value = raw ?? .null
        let text = value.isNull ? "None" : (value.scalarText ?? "")
        if declared == "boolean" { return Self.trueTexts.contains(text.lowercased()) ? Self.onWord : Self.offWord }
        if value.isNumber { return value.isTruthy ? Self.onWord : Self.offWord }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        if declared != "enum" && Self.trueTexts.contains(lowered) { return Self.onWord }
        if declared != "enum" && Self.falseTexts.contains(lowered) { return Self.offWord }
        if trimmed.isEmpty { return "" }
        let base = config.bridge.scheduleEnumLabels.contains(lowered) ? lowered : trimmed
        return base.prefix(1).uppercased() + base.dropFirst()
    }

    // MARK: - schedadd

    /// The control a schedule instruction sets: the device's own declared control
    /// dp (a Boolean takes the bool, an Enum its on / off value).
    func scheduleInstruction(_ device: RosterEntry, on: Bool) -> TuyaTimerFunction {
        let spec = device.raw["spec"]?.objectValue
        var candidates: [TuyaJSONObject] = []
        let power = device.fanPowerDpId ?? config.bridge.defaultDPId
        if let first = spec?[power]?.objectValue { candidates.append(first) }
        for member in spec?.members ?? [] where member.key != power {
            if let declaration = member.value.objectValue { candidates.append(declaration) }
        }
        for declaration in candidates {
            guard let code = declaration["code"]?.stringValue, !code.isEmpty else { continue }
            switch (declaration["type"]?.scalarText ?? "").lowercased() {
            case "boolean": return TuyaTimerFunction(code: code, value: .bool(on))
            case "enum":
                return TuyaTimerFunction(code: code, value: .string(on ? config.bridge.enumOnValue : config.bridge.enumOffValue))
            default: continue
            }
        }
        return TuyaTimerFunction(code: config.bridge.fallbackPowerCode, value: .bool(on))
    }

    /// Creates one timer group under the app's own category.
    func handleSchedAdd(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        guard let id = request.string("id"), let device = entry(id) else {
            return Reply.failure(texts(.unknownDevice))
        }
        guard let loops = Self.loopsMask(request["days"]) else { return Reply.failure(texts(.daysInvalid)) }
        guard let clock = Self.clockText(request["time"]) else { return Reply.failure(texts(.timeInvalid)) }
        var name = ""
        if let raw = request["name"], raw.isTruthy {
            guard let text = raw.stringValue else { return Reply.failure(texts(.badName)) }
            name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(config.bridge.nameMaxLength))
        }
        let function = scheduleInstruction(device, on: request["on"]?.isTruthy ?? false)
        let body = TuyaTimerBody(
            category: config.bridge.scheduleCategory, loops: loops, timeZone: timeZoneOffset(), aliasName: name,
            instruct: [TuyaTimerInstruct(time: clock, functions: [function])])
        switch await timerAdd(id, body: body) {
        case .failed(let failure): return scheduleFailure(failure)
        case .value(let groupId, _): return Reply.ok([("group_id", .string(groupId))])
        }
    }

    // MARK: - scheddel

    func handleSchedDel(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        let target: (device: String, category: String, group: String)
        switch scheduleTarget(request) {
        case .failure(let failure): return failure.reply
        case .success(let found): target = found
        }
        switch await timerRemove(target.device, category: target.category, group: target.group) {
        case .failed(let failure): return scheduleFailure(failure)
        case .value: return Reply.ok()
        }
    }
}
