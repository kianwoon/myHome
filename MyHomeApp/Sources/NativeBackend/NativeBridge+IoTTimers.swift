import Foundation
import TuyaCloud
import TuyaOpenAPI

/// The timer (schedule) calls routed through the shared dispatch (bridge.py
/// `_cloud_reply` :3294): IoT Core's `/v1.0/devices/{id}/timers` routes first
/// (or the App API first for a signed-in account), the App API as the fallback.
/// The handlers keep working on `TuyaTimerEntry`; this file converts what IoT
/// Core answers into that shape and builds the bodies it expects.
extension NativeBridge {
    /// Field names of the IoT Core timer routes (Tuya's wire spelling).
    private enum TimerKey {
        static let category = "category", loops = "loops", timeZone = "time_zone", timezoneID = "timezone_id"
        static let instruct = "instruct", aliasName = "alias_name", time = "time", functions = "functions"
        static let code = "code", value = "value", status = "status", groups = "groups", timers = "timers"
        static let groupID = "group_id", id = "id"
    }

    // MARK: - Routes

    func timerList(_ id: String, category: String?) async -> RemoteOutcome<[TuyaTimerEntry]> {
        await remote(
            iot: { client -> IoTAttempt<[TuyaTimerEntry]> in
                do {
                    let result: OAJSON
                    if let category = category {
                        result = try await client.listTimers(id, category: category)
                    } else {
                        result = try await client.listTimers(id)
                    }
                    return .value(Self.timerEntries(IoTJSON.tuya(result)))
                } catch {
                    return self.iotFailure(error)
                }
            },
            appAPI: { try await $0.timerList(deviceId: id, category: category) })
    }

    func timerAdd(_ id: String, body: TuyaTimerBody) async -> RemoteOutcome<String> {
        await remote(
            iot: { client -> IoTAttempt<String> in
                do {
                    let result = IoTJSON.tuya(try await client.addTimer(id, body: self.iotTimerBody(body, statuses: [])))
                    let created = result.objectValue.map { $0[TimerKey.groupID] ?? .null } ?? result
                    return .value(created.isTruthy ? (created.scalarText ?? "") : "")
                } catch {
                    return self.iotFailure(error)
                }
            },
            appAPI: { try await $0.timerAdd(deviceId: id, body: body) })
    }

    /// `statuses` are the enabled flags of the group's timers, replayed so the
    /// update does not switch a disabled timer back on.
    func timerUpdate(_ id: String, group: String, category: String, body: TuyaTimerBody,
                     statuses: [TuyaJSON]) async -> RemoteOutcome<Void> {
        await remote(
            iot: { client -> IoTAttempt<Void> in
                do {
                    _ = try await client.updateTimerGroup(id, group: group, body: self.iotTimerBody(body, statuses: statuses))
                    return .value(())
                } catch {
                    return self.iotFailure(error)
                }
            },
            appAPI: { try await $0.timerUpdate(deviceId: id, groupId: group, category: category, body: body) })
    }

    func timerRemove(_ id: String, category: String, group: String) async -> RemoteOutcome<Void> {
        await remote(
            iot: { client -> IoTAttempt<Void> in
                do {
                    _ = try await client.deleteTimerGroup(id, category: category, group: group)
                    return .value(())
                } catch {
                    return self.iotFailure(error)
                }
            },
            appAPI: { try await $0.timerRemove(deviceId: id, category: category, groupId: group) })
    }

    func timerStatus(_ id: String, category: String, group: String, enabled: Bool) async -> RemoteOutcome<Void> {
        await remote(
            iot: { client -> IoTAttempt<Void> in
                do {
                    _ = try await client.setTimerGroupStatus(id, category: category, group: group, status: enabled ? 1 : 0)
                    return .value(())
                } catch {
                    return self.iotFailure(error)
                }
            },
            appAPI: { try await $0.timerStatusUpdate(deviceId: id, groupId: group, category: category, enabled: enabled) })
    }

    // MARK: - Request body

    /// The group body of the IoT Core routes: category, loops, the zone's offset
    /// and id, instruct points (with the timers' enabled flag when replayed) and the alias.
    func iotTimerBody(_ body: TuyaTimerBody, statuses: [TuyaJSON]) -> OAJSON {
        var points: [OAJSON] = []
        for (index, point) in body.instruct.enumerated() {
            let functions = point.functions.map { function in
                OAJSON.object(OAObject([(TimerKey.code, .string(function.code)), (TimerKey.value, IoTJSON.oa(function.value))]))
            }
            var object = OAObject([(TimerKey.time, .string(point.time)), (TimerKey.functions, .array(functions))])
            if index < statuses.count { object[TimerKey.status] = IoTJSON.oa(statuses[index]) }
            points.append(.object(object))
        }
        var object = OAObject([
            (TimerKey.category, .string(body.category)), (TimerKey.loops, .string(body.loops)),
            (TimerKey.timeZone, .string(body.timeZone)), (TimerKey.timezoneID, .string(deps.timeZone().identifier)),
            (TimerKey.instruct, .array(points))
        ])
        if let alias = body.aliasName { object[TimerKey.aliasName] = .string(alias) }
        return .object(object)
    }

    // MARK: - Reply conversion

    /// IoT Core's timers `result` as category entries. Tolerant like the bridge:
    /// a category-scoped read is one object, a category may be an object or a
    /// name, a group may be keyed `id` or `group_id`, and a group may carry its
    /// timer directly (`instruct`) instead of a `timers` list.
    static func timerEntries(_ result: TuyaJSON) -> [TuyaTimerEntry] {
        let items: [TuyaJSON]
        switch result {
        case .array(let list): items = list
        case .object: items = [result]
        default: return []
        }
        return items.compactMap { entry -> TuyaTimerEntry? in
            guard let object = entry.objectValue else { return nil }
            var name = ""
            var categoryStatus = TuyaJSON.int(1)
            switch object[TimerKey.category] {
            case .string(let text)?: name = text
            case .object(let raw)?:
                name = raw[TimerKey.category]?.stringValue ?? ""
                categoryStatus = raw[TimerKey.status] ?? categoryStatus
            default: break
            }
            var groups: [TuyaTimerGroup] = []
            if let listed = object[TimerKey.groups]?.arrayValue {
                groups = listed.compactMap { $0.objectValue.map(timerGroup) }
            } else if [TimerKey.groupID, TimerKey.instruct, TimerKey.time].contains(where: { object[$0]?.isTruthy ?? false }) {
                groups = [timerGroup(object)]
            }
            return TuyaTimerEntry(category: TuyaTimerCategory(category: .string(name), status: categoryStatus), groups: groups)
        }
    }

    private static func timerGroup(_ group: TuyaJSONObject) -> TuyaTimerGroup {
        let id = [group[TimerKey.id], group[TimerKey.groupID]].compactMap { $0 }.first { $0.isTruthy }
        var timers: [TuyaTimer] = []
        if let listed = group[TimerKey.timers]?.arrayValue, !listed.isEmpty {
            timers = listed.compactMap { $0.objectValue.map { timer(group, $0) } }
        } else if group[TimerKey.time]?.isTruthy ?? false || !(group[TimerKey.instruct]?.arrayValue?.isEmpty ?? true) {
            timers = [timer(group, TuyaJSONObject())]
        }
        return TuyaTimerGroup(id: text(id), timers: timers)
    }

    /// One timer, its gaps filled from the group's first instruct point and the group itself.
    private static func timer(_ group: TuyaJSONObject, _ timer: TuyaJSONObject) -> TuyaTimer {
        let first = group[TimerKey.instruct]?.arrayValue?.first?.objectValue ?? TuyaJSONObject()
        let listed = timer[TimerKey.functions]?.arrayValue ?? first[TimerKey.functions]?.arrayValue ?? []
        let functions = listed.compactMap { item -> TuyaTimerFunction? in
            guard let object = item.objectValue else { return nil }
            return TuyaTimerFunction(code: text(object[TimerKey.code]), value: object[TimerKey.value] ?? .null)
        }
        func pick(_ key: String, _ others: [TuyaJSONObject]) -> String {
            text(others.compactMap { $0[key] }.first { $0.isTruthy })
        }
        return TuyaTimer(
            time: pick(TimerKey.time, [timer, first, group]), loops: pick(TimerKey.loops, [timer, group]),
            status: timer[TimerKey.status] ?? group[TimerKey.status] ?? .int(0),
            aliasName: pick(TimerKey.aliasName, [timer, group]), functions: functions)
    }

    /// Python `str(value or "")` for a scalar.
    private static func text(_ value: TuyaJSON?) -> String {
        guard let value = value, value.isTruthy else { return "" }
        return value.scalarText ?? ""
    }
}
