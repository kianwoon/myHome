import Combine
import Foundation
import HomeSchedules

/// The Mac's schedules: reads and changes them through the native backend for the shared
/// `ScheduleCenter`, and keeps each Tuya device's own list for its details panel.
@MainActor
public final class MacSchedules: ObservableObject, ScheduleHost {
    /// What the add/edit form collects. `on` nil leaves the stored action as it is.
    public struct Draft {
        public let name: String
        public let days: [Bool]
        /// "HH:MM"
        public let time: String
        public let on: Bool?

        public init(name: String, days: [Bool], time: String, on: Bool?) {
            self.name = name
            self.days = days
            self.time = time
            self.on = on
        }
    }

    /// Tuya schedules by device id, as last read since launch.
    @Published public private(set) var tuya: [String: [DeviceSchedule]] = [:]
    /// The latest failure by device id.
    @Published public private(set) var errors: [String: String] = [:]

    public let scheduleReadsAtOnce: Int
    public private(set) lazy var center = ScheduleCenter(host: self, file: file)

    private let store: DeviceStore
    private let layout: HomeLayout
    private let file: URL?

    private static let tuyaTimeout: TimeInterval = 20
    /// The backend asks a busy light several times.
    private static let lightTimeout: TimeInterval = 30
    /// A light that goes silent halfway is asked again and again to take its earlier timers back; how that
    /// ended must still be heard.
    private static let lightChangeTimeout: TimeInterval = 180

    public init(store: DeviceStore, layout: HomeLayout, readsAtOnce: Int, file: URL?) {
        self.store = store
        self.layout = layout
        self.file = file
        scheduleReadsAtOnce = readsAtOnce
    }

    // MARK: - ScheduleHost

    /// The owners carry the page rows' ids, so a schedule leads back to its device.
    public var scheduleOwners: [ScheduleOwner] {
        layout.entries(store.devices).compactMap { entry in
            let members = entry.members.filter(holdsSchedules)
            guard !members.isEmpty else { return nil }
            return ScheduleOwner(id: entry.id, name: name(of: entry), room: entry.room,
                                 homeNetworkOnly: members.allSatisfy(store.isBriturn),
                                 members: members.map { .init(id: $0.id, name: store.displayTitle(for: $0)) })
        }
    }

    public func readSchedules(memberID: String) async -> [ScheduleSlot]? {
        guard let device = store.devices.first(where: { $0.id == memberID }) else { return nil }
        return store.isBriturn(device) ? await readLight(device) : await readTuya(device)
    }

    public func setSchedule(_ handle: String, memberID: String, enabled: Bool) async -> ScheduleOutcome {
        if isLight(memberID) { return await changeLight(handle, memberID: memberID, ["enable": enabled]) }
        return ScheduleOutcome(done: await change(handle, memberID: memberID, command: "schedtoggle", extra: ["enable": enabled]))
    }

    public func removeSchedule(_ handle: String, memberID: String) async -> ScheduleOutcome {
        if isLight(memberID) { return await changeLight(handle, memberID: memberID, ["remove": true]) }
        return ScheduleOutcome(done: await change(handle, memberID: memberID, command: "scheddel"))
    }

    public func editLightSchedule(_ handle: String, memberID: String, _ edit: LightScheduleEdit) async -> ScheduleOutcome {
        var fields: [String: Any] = ["hour": edit.time.hour, "minute": edit.time.minute, "days": edit.time.days.sorted()]
        if let on = edit.action?.isOn { fields["on"] = on }
        return await changeLight(handle, memberID: memberID, fields)
    }

    // MARK: - One device's own list
    // Read again whatever the answer: a change without a confirmation may still have landed.

    public func setEnabled(_ schedule: DeviceSchedule, of device: Device, _ enabled: Bool) async {
        _ = await setSchedule(schedule.id, memberID: device.id, enabled: enabled)
        await center.refresh(memberIDs: [device.id])
    }

    public func remove(_ schedule: DeviceSchedule, of device: Device) async {
        _ = await removeSchedule(schedule.id, memberID: device.id)
        await center.refresh(memberIDs: [device.id])
    }

    public func add(_ draft: Draft, to device: Device) async -> Bool {
        let done = await send(["cmd": "schedadd", "id": device.id, "name": draft.name, "days": Self.flags(draft.days),
                               "time": draft.time, "on": draft.on ?? true], deviceID: device.id) != nil
        await center.refresh(memberIDs: [device.id])
        return done
    }

    public func edit(_ schedule: DeviceSchedule, of device: Device, with draft: Draft) async -> Bool {
        var extra: [String: Any] = ["name": draft.name, "days": Self.flags(draft.days), "time": draft.time]
        if let on = draft.on { extra["on"] = on }
        let done = await change(schedule.id, memberID: device.id, command: "schededit", extra: extra)
        await center.refresh(memberIDs: [device.id])
        return done
    }

    // MARK: - Backend

    private func holdsSchedules(_ device: Device) -> Bool {
        store.isPlainTuya(device) || (store.isBriturn(device) && !device.isBLE)
    }

    private func name(of entry: HomeEntry) -> String {
        switch entry {
        case .lightGroup(let name, _): return name
        case .device(let device): return store.displayTitle(for: device)
        }
    }

    private func readTuya(_ device: Device) async -> [ScheduleSlot]? {
        guard let reply = await send(["cmd": "schedules", "id": device.id], deviceID: device.id),
              let data = try? JSONSerialization.data(withJSONObject: reply["schedules"] ?? []),
              let schedules = try? JSONDecoder().decode([DeviceSchedule].self, from: data) else { return nil }
        tuya[device.id] = schedules
        return schedules.compactMap(ScheduleSlot.init(tuya:))
    }

    private func readLight(_ device: Device) async -> [ScheduleSlot]? {
        guard device.hasAddress,
              let reply = await send(["cmd": "briturntimers", "id": device.id], deviceID: device.id,
                                     timeout: Self.lightTimeout) else { return nil }
        return Self.lightSlots(reply)
    }

    private func isLight(_ id: String) -> Bool {
        store.devices.first { $0.id == id }.map(store.isBriturn) ?? false
    }

    private func changeLight(_ handle: String, memberID: String, _ fields: [String: Any]) async -> ScheduleOutcome {
        let command: [String: Any] = ["cmd": "briturntimerchange", "id": memberID, "handle": handle]
        guard let reply = await request(command.merging(fields) { own, _ in own }, deviceID: memberID,
                                        timeout: Self.lightChangeTimeout) else { return .unconfirmed }
        guard Self.isDone(reply) else {
            return ScheduleOutcome(lightFailure: reply["reason"] as? String, held: Self.lightSlots(reply) ?? [])
        }
        return .confirmed(handle: reply["handle"] as? String)
    }

    /// The timers a backend reply lists, each with its handle.
    private static func lightSlots(_ reply: [String: Any]) -> [ScheduleSlot]? {
        guard let timers = reply["timers"] as? [[String: Any]] else { return nil }
        let handles = reply["handles"] as? [String] ?? []
        return timers.enumerated().compactMap { index, timer in
            ScheduleSlot(light: timer, index: index, handle: handles.indices.contains(index) ? handles[index] : nil)
        }
    }

    private func change(_ handle: String, memberID: String, command: String, extra: [String: Any] = [:]) async -> Bool {
        guard let split = handle.lastIndex(of: "/") else { return false }
        let target: [String: Any] = ["cmd": command, "id": memberID, "category": String(handle[..<split]),
                                     "group_id": String(handle[handle.index(after: split)...])]
        return await send(target.merging(extra) { _, new in new }, deviceID: memberID) != nil
    }

    /// The reply when the backend confirmed the command; nil keeps the reason in `errors`.
    private func send(_ payload: [String: Any], deviceID: String,
                      timeout: TimeInterval = MacSchedules.tuyaTimeout) async -> [String: Any]? {
        await request(payload, deviceID: deviceID, timeout: timeout).flatMap { Self.isDone($0) ? $0 : nil }
    }

    private static func isDone(_ reply: [String: Any]) -> Bool { reply["ok"] as? Bool == true }

    /// Any answer from the backend, a refusal too; the reason of a failure is kept in `errors`.
    private func request(_ payload: [String: Any], deviceID: String, timeout: TimeInterval) async -> [String: Any]? {
        do {
            let reply = try await store.bridge.request(payload, timeout: timeout)
            errors[deviceID] = Self.isDone(reply) ? nil : reply["error"] as? String ?? "The schedule request failed."
            return reply
        } catch {
            errors[deviceID] = error.localizedDescription
            return nil
        }
    }

    private static func flags(_ days: [Bool]) -> [Int] { days.map { $0 ? 1 : 0 } }
}

extension ScheduleSlot {
    /// Nil for a group the cloud lists without a time.
    public init?(tuya schedule: DeviceSchedule) {
        guard let time = ScheduleTime(clock: schedule.time, days: Set(schedule.dayIndexes)) else { return nil }
        self.init(handle: schedule.id, time: time, action: ScheduleAction(word: schedule.actionLabel),
                  enabled: schedule.isEnabled)
    }

    /// One of a light's own timers, nil for an empty slot. Without a handle it is shown only.
    init?(light timer: [String: Any], index: Int, handle: String?) {
        let names = DeviceSchedule.dayNames.map { $0.lowercased() }
        let days = (timer["days"] as? [String] ?? []).compactMap { names.firstIndex(of: $0.lowercased()) }
        guard let time = ScheduleTime(clock: timer["time"] as? String ?? "", days: Set(days)) else { return nil }
        self.init(handle: handle ?? String(index), time: time, action: ScheduleAction(word: timer["action"] as? String ?? ""),
                  enabled: timer["active"] as? Bool == true, editable: handle != nil)
    }
}

private extension ScheduleTime {
    init?(clock: String, days: Set<Int>) {
        let parts = clock.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        self.init(hour: parts[0], minute: parts[1], days: days)
    }
}

private extension ScheduleAction {
    /// The backend's word for an action: "ON", "off", "Open".
    init(word: String) {
        let effect = Effect(rawValue: word.lowercased()) ?? .other
        self.init(effect: effect, text: effect == .other ? word : effect.rawValue.capitalized)
    }
}
