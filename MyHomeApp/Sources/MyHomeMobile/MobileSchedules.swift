import BriturnLAN
import Foundation
import HomeSchedules
import TuyaCloud

/// The home's schedules for the shared `ScheduleCenter`: Tuya devices through the cloud, Briturn
/// lights read from the light itself on the home network.
@MainActor
final class MobileSchedules: ScheduleHost {
    private(set) lazy var center = ScheduleCenter(host: self, file: Self.file)
    private let context: HomeContext
    private var lights: BriturnTimerReader?

    private static let file = try? FileManager.default
        .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        .appendingPathComponent("schedules.json")

    init(context: HomeContext) { self.context = context }

    // MARK: - ScheduleHost

    /// The lights' own limit on simultaneous connections; one at a time without that setting.
    var scheduleReadsAtOnce: Int { context.settings?.briturnLAN?.groupChunkSize ?? 1 }

    /// The owners carry the items' keys, so a schedule leads back to its device.
    var scheduleOwners: [ScheduleOwner] {
        let rooms = Dictionary(context.rooms.flatMap { room in room.items.map { ($0.key, room.name) } },
                               uniquingKeysWith: { first, _ in first })
        return context.allItems.compactMap { item in
            let members = members(of: item)
            guard !members.isEmpty else { return nil }
            var isLight = false
            if case .lights = item { isLight = true }
            return ScheduleOwner(id: item.key, name: item.title, room: rooms[item.key] ?? nil,
                                 homeNetworkOnly: isLight, members: members)
        }
    }

    private func members(of item: HomeItem) -> [ScheduleOwner.Member] {
        switch item {
        case .device(let row): return [.init(id: row.id, name: row.device.name)]
        case .lights(let group):
            return group.rows.filter { !$0.device.isBluetoothOnly }.map { .init(id: $0.id, name: $0.displayName) }
        case .speaker, .cast: return []
        }
    }

    func readSchedules(memberID: String) async -> [ScheduleSlot]? {
        if let model = model(memberID) {
            guard await model.load() else { return nil }
            return model.items.compactMap { slot($0, model: model) }
        }
        return await readLight(memberID)
    }

    func setSchedule(_ handle: String, memberID: String, enabled: Bool) async -> ScheduleOutcome {
        if isLight(memberID) { return await changeLight(handle, memberID, .enabled(enabled)) }
        guard let (model, item) = await stored(handle, memberID: memberID) else { return .unconfirmed }
        return ScheduleOutcome(done: await model.setEnabled(item, enabled))
    }

    func editLightSchedule(_ handle: String, memberID: String, _ edit: LightScheduleEdit) async -> ScheduleOutcome {
        await changeLight(handle, memberID, .edited(hour: edit.time.hour, minute: edit.time.minute,
                                                    weekdays: edit.time.days, on: edit.action?.isOn))
    }

    func removeSchedule(_ handle: String, memberID: String) async -> ScheduleOutcome {
        if isLight(memberID) { return await changeLight(handle, memberID, .removed) }
        guard let (model, item) = await stored(handle, memberID: memberID) else { return .unconfirmed }
        return ScheduleOutcome(done: await model.remove(item))
    }

    // MARK: - Tuya

    /// The device's schedule as the cloud holds it now; every change starts from this, never from an earlier read.
    func stored(_ handle: String, memberID: String) async -> (model: ScheduleModel, item: TuyaScheduleItem)? {
        guard let model = model(memberID), await model.load() else { return nil }
        return model.items.first { $0.id == handle }.map { (model, $0) }
    }

    /// Made for each use, so it belongs to the account signed in now.
    private func model(_ id: String) -> ScheduleModel? {
        context.tuya?.allRows.first { $0.id == id }.flatMap(context.deviceModel)?.makeScheduleModel()
    }

    private func slot(_ item: TuyaScheduleItem, model: ScheduleModel) -> ScheduleSlot? {
        guard let clock = TuyaScheduleClock.parse(item.time), let function = item.functions.first else { return nil }
        return ScheduleSlot(handle: item.id, time: ScheduleTime(hour: clock.hour, minute: clock.minute, days: item.days),
                            action: action(function, model: model), enabled: item.enabled)
    }

    /// The power control reads as on or off and a choice as its option; anything else names its control.
    private func action(_ function: TuyaTimerFunction, model: ScheduleModel) -> ScheduleAction {
        let spec = model.row.spec
        let words = TuyaScheduleAction.describe(function, spec: spec, onText: ScheduleText.onText(), offText: ScheduleText.offText())
        guard let on = function.value.boolValue else {
            let isChoice = function.value.stringValue != nil
            return ScheduleAction(effect: .other, text: isChoice ? words.value : named(words))
        }
        let power = context.deviceModel(model.row)?.powerControl
        let isPower = power.map { function.code == $0.dpId || function.code == $0.code } ?? false
        return isPower ? ScheduleAction(effect: on ? .on : .off, text: words.value)
            : ScheduleAction(effect: .other, text: named(words))
    }

    private func named(_ words: TuyaScheduleActionText) -> String {
        String(format: String(localized: "schedule.action.format"), words.label, words.value)
    }

    // MARK: - Lights

    private func isLight(_ id: String) -> Bool { context.briturn.rows.contains { $0.id == id } }

    private var lightHosts: Set<String> { Set(context.briturn.rows.compactMap(\.device.localIP)) }

    /// One reader for every light, so changes to one light wait for each other.
    private func lightReader() -> BriturnTimerReader? {
        guard let settings = context.settings, let config = settings.briturnLAN else { return nil }
        let reader = lights ?? BriturnTimerReader(config: config, trustFor: settings.statusPollSeconds)
        lights = reader
        return reader
    }

    private func readLight(_ id: String) async -> [ScheduleSlot]? {
        await lightReader()?.timers(of: id, hosts: lightHosts).map(Self.slots)
    }

    private static func slots(_ read: BriturnTimersResult) -> [ScheduleSlot] {
        read.timers.enumerated().compactMap { index, slot in
            ScheduleSlot(light: slot, index: index, handle: read.handles.indices.contains(index) ? read.handles[index] : nil)
        }
    }

    private func changeLight(_ handle: String, _ id: String, _ change: BriturnTimerChange) async -> ScheduleOutcome {
        guard let reader = lightReader() else { return .unconfirmed }
        do {
            return .confirmed(handle: try await reader.change(handle, of: id, hosts: lightHosts, change))
        } catch {
            let held = (error as? BriturnTimersNotRestored).map { Self.slots($0.held) } ?? []
            return ScheduleOutcome(lightFailure: BriturnTimerFailure(error).rawValue, held: held)
        }
    }
}

private extension ScheduleSlot {
    /// One of a light's own timers, nil for an empty slot. Without a handle it is shown only.
    init?(light slot: BriturnTimerSlot, index: Int, handle: String?) {
        guard let clock = slot.time.flatMap(TuyaScheduleClock.parse) else { return nil }
        let action: ScheduleAction
        switch slot.action.flatMap(ScheduleAction.Effect.init(rawValue:)) {
        case .on?: action = ScheduleAction(effect: .on, text: ScheduleText.onText())
        case .off?: action = ScheduleAction(effect: .off, text: ScheduleText.offText())
        default: action = ScheduleAction(effect: .other, text: slot.action ?? "")
        }
        self.init(handle: handle ?? String(index),
                  time: ScheduleTime(hour: clock.hour, minute: clock.minute, days: BriturnTimers.weekdays(slot.days)),
                  action: action, enabled: slot.active, editable: handle != nil)
    }
}
