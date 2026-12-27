import Combine
import Foundation
import HomeReach
import OSLog
import TuyaCloud

/// One device row: identity, online state, and its product spec if known.
struct DeviceRow: Identifiable, Equatable {
    let device: TuyaDevice
    let online: Bool?
    let spec: TuyaProductSpec?
    var id: String { device.id }
}

struct RoomGroup: Identifiable, Equatable {
    /// Nil collects devices that no room claims.
    let room: String?
    let rows: [DeviceRow]
    var id: String { room ?? "" }
}

/// Devices grouped by room, loaded from the cloud.
@MainActor
final class HomeModel: ObservableObject {
    @Published private(set) var groups: [RoomGroup] = []
    @Published private(set) var errorCode: String?
    @Published private(set) var loading = false
    /// Whether refreshes get through to the cloud; `errorCode` holds every other failure.
    @Published private(set) var reach = CloudReach()

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "tuyahome")
    let service: CloudService
    let settings: AppSettings
    private let onSessionExpired: () -> Void
    private let onSessionUsed: () async -> Void
    /// One DeviceModel per device, shared by tiles, room switches and
    /// DeviceView so they all show the same confirmed state.
    private var models: [String: DeviceModel] = [:]
    private var forwards: [String: AnyCancellable] = [:]
    /// Last successfully loaded lookups, kept across failed refreshes.
    /// {device id: room name}, kept across launches. Each fresh read is merged
    /// over it (`TuyaRoomPlacements`): a room whose own request failed must not
    /// drop its devices into "Other" for that refresh, but a complete read that
    /// leaves a device out does, as every other app shows it.
    private var rooms: [String: String]
    /// The last room each device was ever seen in, kept across launches and after `rooms` drops it.
    /// Adding a device again gives it a new cloud record in no room, and the add can take several
    /// tries with refreshes in between, so its old room is only known from here.
    private var lastRooms: [String: String]
    static let lastRoomsDefaultsKey = "myhome.tuyaLastRooms"
    private var online: [String: Bool] = [:]
    /// What the last device list said about each device: its last report and the values it kept.
    /// Kept across failed refreshes; handed to each model, which keeps them as reach facts.
    private var listStates: [String: TuyaCloudListState] = [:]
    /// When each device was last listed online by a refresh (`DeviceSeenStore`).
    private var seenOnline: [String: Date]
    private let seenStore: DeviceSeenStore
    private var specs: [String: TuyaProductSpec] = [:]
    static let roomsDefaultsKey = "myhome.tuyaRoomMap"
    private let defaults: UserDefaults
    /// Handed to every DeviceModel; nil = cloud only.
    private let bluetooth: TuyaBLERoute?

    /// Handed to every DeviceModel; nil = schema names the phone cannot read stay as the code.
    private let translator: DatapointNameTranslator?

    init(service: CloudService, settings: AppSettings, onSessionExpired: @escaping () -> Void,
         onSessionUsed: @escaping () async -> Void, defaults: UserDefaults = .standard,
         bluetooth: TuyaBLERoute? = nil, translator: DatapointNameTranslator? = nil) {
        self.translator = translator
        self.bluetooth = bluetooth
        self.defaults = defaults
        seenStore = DeviceSeenStore(defaults: defaults)
        seenOnline = seenStore.load()
        let saved = defaults.dictionary(forKey: Self.roomsDefaultsKey) as? [String: String] ?? [:]
        rooms = saved
        lastRooms = (defaults.dictionary(forKey: Self.lastRoomsDefaultsKey) as? [String: String] ?? [:]).merging(saved) { $1 }
        self.service = service
        self.settings = settings
        self.onSessionExpired = onSessionExpired
        self.onSessionUsed = onSessionUsed
    }

    /// The refresh in flight; a second caller (Home, Rooms, Voice, Siri)
    /// joins it instead of sending the same calls again.
    private let shared = SharedRefresh()

    /// `replacing`: start over instead of joining, for a return to the app (`SharedRefresh`).
    func refresh(replacing: Bool = false) async {
        await shared.run(replacing: replacing) { [weak self] in await self?.performRefresh() }
    }

    /// Refreshes again when the last refresh could not reach the cloud (`CloudReach`); the poll asks
    /// each time, so that refresh does not wait for the regular full one.
    func retryMissedRefresh() async {
        if reach.retryDue { await refresh() }
    }

    private func performRefresh() async {
        loading = true
        // A replaced refresh leaves the flag to the one that took its place.
        defer { if !Task.isCancelled { loading = false } }
        var failures = TuyaRefreshFailures()
        let devices: [TuyaDevice]
        do { devices = try await runStep("devices") { try await service.devices() } } catch {
            failures.add(error)
            settle(failures)
            return
        }
        await readDecorations(of: devices, failures: &failures)
        guard !Task.isCancelled else { return }
        let rows = devices.map {
            DeviceRow(device: $0, online: online[$0.id], spec: specs[$0.productId])
        }
        groups = Self.group(rows, rooms: rooms)
        syncModels(rows)
        guard settle(failures) else { return }
        await onSessionUsed()
        await loadStates()
    }

    /// Room, online and spec lookups only decorate the list: a failure
    /// there must not hide the devices themselves.
    /// A failed lookup keeps the last known values rather than wiping them.
    private func readDecorations(of devices: [TuyaDevice], failures: inout TuyaRefreshFailures) async {
        do {
            let placements = try await runStep("rooms") { try await service.roomPlacements() }
            rooms = placements.merged(over: rooms, listed: devices.map(\.id))
            lastRooms.merge(rooms) { $1 }
            defaults.set(rooms, forKey: Self.roomsDefaultsKey)
            defaults.set(lastRooms, forKey: Self.lastRoomsDefaultsKey)
        } catch { failures.add(error) }
        do {
            let states = try await runStep("states") { try await service.deviceListStates() }
            listStates = states
            online = states.compactMapValues(\.online)
            // Only a device listed online is stamped: a failed lookup or an offline one keeps its old time.
            let now = Date()
            for (id, isOnline) in online where isOnline { seenOnline[id] = now }
            seenStore.save(seenOnline)
        } catch { failures.add(error) }
        do {
            let fresh = try await runStep("specs") { try await service.productSpecs(productIds: devices.map { $0.productId }) }
            specs.merge(fresh) { $1 }
        } catch { failures.add(error) }
    }

    /// Records how a refresh ended: an expired session signs out, an unreached cloud goes to `reach`
    /// (retried, then shown), any other failure is shown at once. False when the session expired, or when the refresh was replaced:
    /// how that one ended says nothing about the cloud.
    @discardableResult private func settle(_ failures: TuyaRefreshFailures) -> Bool {
        guard !Task.isCancelled else { return false }
        if failures.sessionExpired {
            onSessionExpired()
            return false
        }
        if let missed = failures.unreached { reach.missed(missed.code) } else { reach.answered() }
        errorCode = failures.refused.map(ErrorText.code)
        return true
    }

    /// Runs one step of a refresh and logs a failure with the step's name and how long it took:
    /// a time far over the request timeout means the app was suspended meanwhile.
    /// An answer that arrives after the refresh was replaced is dropped here, so no step stores it.
    private func runStep<T>(_ step: String, _ work: () async throws -> T) async throws -> T {
        let started = Date()
        let answer: T
        do { answer = try await work() } catch {
            let seconds = Int(Date().timeIntervalSince(started))
            Self.log.error("refresh failed step=\(step, privacy: .public) code=\(ErrorText.code(error), privacy: .public) seconds=\(seconds, privacy: .public)")
            throw error
        }
        try Task.checkCancellation()
        return answer
    }

    /// Whether "Remove…" can be offered: the remove call comes from the `tuyaBLEActivation` api config.
    var canRemoveDevices: Bool { settings.tuyaBLEActivation != nil }

    /// Removes a device from the home in the cloud (Smart Life's "Disconnect"; with `wipe`, its
    /// "Disconnect and wipe data"), then reloads the list. True when the cloud accepted it; a refusal
    /// is shown through `errorCode`.
    func removeDevice(id: String, wipe: Bool) async -> Bool {
        guard let api = settings.tuyaBLEActivation?.api else { return false }
        do {
            try await service.activationRemove(devId: id, api: api, resetFactory: wipe)
        } catch {
            if ErrorText.isSession(error) { onSessionExpired() } else { errorCode = ErrorText.code(error) }
            return false
        }
        groups = groups.map { RoomGroup(room: $0.room, rows: $0.rows.filter { $0.id != id }) }.filter { !$0.rows.isEmpty }
        await refresh()
        return true
    }

    /// The room a device was last seen in, even when the cloud has it in none now.
    func lastRoom(of id: String) -> String? { lastRooms[id] }

    /// The shared model for `row`; nil for a device the last refresh did not list.
    func model(for row: DeviceRow) -> DeviceModel? { models[row.id] }

    var allRows: [DeviceRow] { groups.flatMap(\.rows) }

    /// Keeps a model per listed device, rebuilding one only when its device
    /// or spec changed (its controls are fixed at init); drops vanished ones.
    private func syncModels(_ rows: [DeviceRow]) {
        for row in rows {
            if let existing = models[row.id], existing.row.device == row.device, existing.row.spec == row.spec {
                existing.updateRoom(rooms[row.id])
                existing.updateLink(online: row.online, lastSeen: seenOnline[row.id])
                existing.updateCloudList(listStates[row.id])
                continue
            }
            let model = DeviceModel(row: row, service: service, settings: settings,
                                    onSessionExpired: onSessionExpired, onSessionUsed: onSessionUsed,
                                    onRenamed: { [weak self] in await self?.refresh() },
                                    bluetooth: bluetooth, roomName: rooms[row.id], translator: translator)
            model.updateLink(online: row.online, lastSeen: seenOnline[row.id])
            model.updateCloudList(listStates[row.id])
            models[row.id] = model
            // Counts and the "On now" strip read these models' values.
            forwards[row.id] = model.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        }
        let listed = Set(rows.map(\.id))
        for id in models.keys where !listed.contains(id) {
            models[id] = nil
            forwards[id] = nil
        }
    }

    /// Reads the current values of every switchable device and every device with a battery
    /// level (shown on its tile). The cloud has no bulk status call, so this is one request per
    /// such device.
    private func loadStates() async {
        let switchable = models.values.filter { $0.powerControl != nil || $0.batteryDatapoint != nil }
        await withTaskGroup(of: Void.self) { group in
            for model in switchable { group.addTask { await model.load() } }
        }
    }

    /// Named rooms sorted by name, unassigned devices last.
    static func group(_ rows: [DeviceRow], rooms: [String: String]) -> [RoomGroup] {
        let byRoom = Dictionary(grouping: rows) { rooms[$0.device.id] }
        let named = byRoom.keys.compactMap { $0 }.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        var result = named.map { RoomGroup(room: $0, rows: sorted(byRoom[$0] ?? [])) }
        if let rest = byRoom[nil] { result.append(RoomGroup(room: nil, rows: sorted(rest))) }
        return result
    }

    private static func sorted(_ rows: [DeviceRow]) -> [DeviceRow] {
        rows.sorted { $0.device.name.localizedStandardCompare($1.device.name) == .orderedAscending }
    }
}
