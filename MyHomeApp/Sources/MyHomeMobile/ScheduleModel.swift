import Foundation
import TuyaCloud

/// What the add/edit sheet collects: a clock time, weekdays (none = once) and
/// one dp assignment. The dp is a spec dp id; nothing is keyed on a code.
struct ScheduleDraft: Equatable {
    var hour: Int
    var minute: Int
    /// Monday-first indexes; empty means once.
    var days: Set<Int>
    var dpId: String
    var value: TuyaJSON
}

/// The timers of one device: load, add, edit, delete and enable/disable,
/// through the cloud timer calls. Same error-code and session handling as
/// DeviceModel.
@MainActor
final class ScheduleModel: ObservableObject {
    @Published private(set) var items: [TuyaScheduleItem] = []
    @Published private(set) var errorCode: String?
    @Published private(set) var loading = false
    /// Id of the schedule a call is in flight for, or "" while one is added.
    @Published private(set) var busyId: String?

    let row: DeviceRow
    private let service: CloudService
    private let settings: AppSettings
    private let onSessionExpired: () -> Void
    private let onSessionUsed: () async -> Void

    init(row: DeviceRow, service: CloudService, settings: AppSettings,
         onSessionExpired: @escaping () -> Void, onSessionUsed: @escaping () async -> Void) {
        self.row = row
        self.service = service
        self.settings = settings
        self.onSessionExpired = onSessionExpired
        self.onSessionUsed = onSessionUsed
    }

    private var deviceId: String { row.device.id }

    /// True when the cloud answered.
    @discardableResult
    func load() async -> Bool {
        loading = true
        defer { loading = false }
        return await perform { [self] in
            let entries = try await service.timerList(deviceId: deviceId, category: nil)
            items = TuyaScheduleItem.items(from: entries)
        }
    }

    /// True when the cloud accepted the new schedule.
    @discardableResult
    func add(_ draft: ScheduleDraft) async -> Bool {
        busyId = ""
        defer { busyId = nil }
        let body = body(for: draft, category: settings.scheduleCategory, alias: nil)
        let done = await perform { [self] in _ = try await service.timerAdd(deviceId: deviceId, body: body) }
        if done { await load() }
        return done
    }

    /// True when the cloud accepted the change.
    @discardableResult
    func update(_ item: TuyaScheduleItem, with draft: ScheduleDraft) async -> Bool {
        busyId = item.id
        defer { busyId = nil }
        let body = TuyaScheduleAction.updateBody(
            for: item, hour: draft.hour, minute: draft.minute, days: draft.days, dpId: draft.dpId,
            value: draft.value, timeZoneSeconds: TimeZone.current.secondsFromGMT())
        let done = await perform { [self] in
            try await service.timerUpdate(deviceId: deviceId, groupId: item.groupId,
                                          category: item.category, body: body)
            // A group update can switch a disabled timer back on: keep it off.
            if !item.enabled {
                try await service.timerStatusUpdate(deviceId: deviceId, groupId: item.groupId,
                                                    category: item.category, enabled: false)
            }
        }
        if done { await load() }
        return done
    }

    /// True when the cloud accepted the removal.
    @discardableResult
    func remove(_ item: TuyaScheduleItem) async -> Bool {
        busyId = item.id
        defer { busyId = nil }
        let done = await perform { [self] in
            try await service.timerRemove(deviceId: deviceId, category: item.category, groupId: item.groupId)
        }
        if done { await load() }
        return done
    }

    /// True when the cloud accepted the change.
    @discardableResult
    func setEnabled(_ item: TuyaScheduleItem, _ enabled: Bool) async -> Bool {
        busyId = item.id
        defer { busyId = nil }
        let done = await perform { [self] in
            try await service.timerStatusUpdate(deviceId: deviceId, groupId: item.groupId,
                                                category: item.category, enabled: enabled)
        }
        if done { await load() }
        return done
    }

    /// The timer body for a draft, in the phone's current time zone.
    func body(for draft: ScheduleDraft, category: String, alias: String?) -> TuyaTimerBody {
        TuyaScheduleAction.body(
            category: category, hour: draft.hour, minute: draft.minute, days: draft.days,
            dpId: draft.dpId, value: draft.value,
            timeZoneSeconds: TimeZone.current.secondsFromGMT(), aliasName: alias)
    }

    /// Runs one cloud call: clears the error on success, shows the error code
    /// (or signs out on an expired session) on failure. True on success.
    private func perform(_ call: () async throws -> Void) async -> Bool {
        do {
            try await call()
            errorCode = nil
            await onSessionUsed()
            return true
        } catch {
            if ErrorText.isSession(error) { onSessionExpired() } else { errorCode = ErrorText.code(error) }
            return false
        }
    }
}
