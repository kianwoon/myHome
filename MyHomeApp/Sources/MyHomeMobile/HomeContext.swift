import CastControl
import Combine
import Foundation
import HomeSync
import KEFControl

/// Everything the Home and Rooms tabs share: the Tuya home (present while
/// Tuya is signed in), the Briturn model, favorites and room assignments.
/// It owns no network logic; it reads and drives the existing models.
@MainActor
final class HomeContext: ObservableObject {
    let session: SessionModel
    let briturn: BriturnModel
    let speakers: SpeakerModel
    let casts: CastModel
    let favorites: FavoritesStore
    let keepOn: KeepOnStore
    /// Brings `keepOn` marks made on the other devices: told of each request, and an off then waits for the latest.
    weak var sync: HomeSyncEngine?
    let assignments: RoomAssignments
    /// The quiet devices the user hid from Home (docs/reachability-design.md, S5).
    let hiddenFromHome: HiddenFromHomeStore
    /// Bluetooth route for Tuya devices; nil when the plist has no `tuyaBLE` section.
    let tuyaBLE: TuyaBLERoute?
    /// Translates schema datapoint names the phone's language cannot read; nil = none.
    let translator: DatapointNameTranslator?
    @Published private(set) var tuya: HomeModel?
    private var upstream: [AnyCancellable] = []
    private var tuyaForward: AnyCancellable?

    init(session: SessionModel, briturn: BriturnModel, speakers: SpeakerModel, casts: CastModel,
         favorites: FavoritesStore, keepOn: KeepOnStore, assignments: RoomAssignments, tuyaBLE: TuyaBLERoute? = nil,
         translator: DatapointNameTranslator? = nil, hiddenFromHome: HiddenFromHomeStore? = nil) {
        self.translator = translator
        self.hiddenFromHome = hiddenFromHome ?? HiddenFromHomeStore()
        self.tuyaBLE = tuyaBLE
        self.session = session
        self.briturn = briturn
        self.speakers = speakers
        self.casts = casts
        self.favorites = favorites
        self.keepOn = keepOn
        self.assignments = assignments
        // Views observe only this object, so any upstream change republishes.
        upstream = ([briturn.objectWillChange.eraseToAnyPublisher(),
                    speakers.objectWillChange.eraseToAnyPublisher(),
                    casts.objectWillChange.eraseToAnyPublisher(),
                    favorites.objectWillChange.eraseToAnyPublisher(),
                    keepOn.objectWillChange.eraseToAnyPublisher(),
                    assignments.objectWillChange.eraseToAnyPublisher(),
                    self.hiddenFromHome.objectWillChange.eraseToAnyPublisher()]
            + [tuyaBLE?.objectWillChange.eraseToAnyPublisher()].compactMap { $0 }).map { publisher in
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }
        }
    }

    var settings: AppSettings? { session.settings }

    /// Creates the Tuya home when Tuya connects, drops it when it disconnects.
    func syncTuya(connected: Bool) async {
        guard connected, let service = session.service, let settings = session.settings else {
            tuyaBLE?.setSecKeySource(nil)
            tuya = nil
            tuyaForward = nil
            return
        }
        tuyaBLE?.setSecKeySource { try await service.deviceSecKey(deviceId: $0) }
        if tuya == nil {
            let model = HomeModel(
                service: service, settings: settings,
                onSessionExpired: { [session] in session.sessionExpired() },
                onSessionUsed: { [session] in await session.persistSession() },
                bluetooth: tuyaBLE, translator: translator)
            tuya = model
            tuyaForward = model.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        }
        await tuya?.refresh()
    }

    /// Speaker reads are started, never awaited: a speaker that does not answer
    /// (the phone is off the home network) must not hold up the Tuya and light
    /// refresh, nor a Siri or agent request. Only a user gesture
    /// (`userInitiated`) forces them past back-off. `returning` = the app is back in front: a Tuya
    /// refresh from before it left is replaced, not joined (the lights always start their own).
    func refresh(userInitiated: Bool = false, returning: Bool = false) async {
        if userInitiated {
            speakers.refreshAllInBackground()
            casts.refreshAllInBackground()
        } else {
            speakers.refreshDueInBackground()
            casts.refreshDueInBackground()
        }
        async let tuyaDone: Void = tuya?.refresh(replacing: returning) ?? ()
        async let lights: Void = briturn.refresh()
        _ = await (tuyaDone, lights)
    }

    /// Keeps state current while the app is in front, like the desktop's
    /// poll: light states every `statusPollSeconds`, and a full reload (device
    /// lists and every state) every `deviceSyncEveryPolls` polls. A Tuya refresh
    /// that missed the cloud is run again at the next poll. Returns when the calling task is cancelled (the app left the foreground).
    func pollWhileActive() async {
        guard let settings = settings else { return }
        // Speakers read on their own interval (KEFConfig), starting now.
        speakers.refreshDueInBackground()
        casts.refreshDueInBackground()
        var polls = 0
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(settings.statusPollSeconds)) } catch { return }
            polls += 1
            if polls >= settings.deviceSyncEveryPolls {
                polls = 0
                await refresh()
            } else {
                speakers.refreshDueInBackground()
                casts.refreshDueInBackground()
                async let retried: Void = tuya?.retryMissedRefresh() ?? ()
                await briturn.pollStates()
                await retried
            }
            await tuyaBLE?.refreshNearby(devices: tuya?.groups.flatMap(\.rows).map(\.device) ?? [])
        }
    }

    /// Whether `item` has something to switch. A device with a power control always has: it is never
    /// greyed out for being unreachable (R3), a tap tries every path. Whether a tap on its tile
    /// toggles or opens its page is `tileTapAction`, and an unconfirmed value is never toggled blind (R4).
    func canToggle(_ item: HomeItem) -> Bool {
        if case .device(let row) = item {
            return deviceModel(row)?.powerControl != nil
        }
        return isOn(item) != nil
    }

    // MARK: - Rooms and items

    var briturnGroups: [BriturnGroup] {
        if case .signedIn = briturn.phase { return briturn.groups }
        return []
    }

    private var roomList: HomeRoomList {
        HomeRoom.build(tuya: tuya?.groups ?? [], groups: briturnGroups, assignments: assignments.byGroup,
                       speakers: speakers.sortedRecords, casts: casts.sortedRecords)
    }

    /// The real rooms: Tuya rooms, speakers on their own, and the bucket of devices in no room.
    /// A light group no room claims is never one of them.
    var rooms: [HomeRoom] { roomList.rooms }

    /// Light groups with no assignment to a room that exists right now.
    var unassignedGroups: [BriturnGroup] { roomList.unassignedGroups }

    /// The unassigned groups as tiles, for the Rooms tab and the iPad Home.
    var unassignedLightItems: [HomeItem] { unassignedGroups.map(HomeItem.lights) }

    /// Whether the "sort into rooms" offer makes sense: there are groups to sort and rooms to put
    /// them in (before Tuya loads there are none, and every group reads as unassigned).
    var canSortLights: Bool { !unassignedGroups.isEmpty && !tuyaRoomNames.isEmpty }

    /// Looked up live, so a detail screen follows refreshes and reassignments.
    func room(id: String) -> HomeRoom? { rooms.first { $0.id == id } }

    /// Speakers come last (see `turnAllOff`).
    var allItems: [HomeItem] {
        (tuya?.allRows ?? []).map(HomeItem.device) + briturnGroups.map(HomeItem.lights)
            + speakers.sortedRecords.map(HomeItem.speaker) + casts.sortedRecords.map(HomeItem.cast)
    }

    func item(key: String) -> HomeItem? { allItems.first { $0.key == key } }

    var favoriteItems: [HomeItem] { allItems.filter { favorites.contains($0.key) } }

    /// Names of the Tuya rooms a group can be assigned to.
    var tuyaRoomNames: [String] { (tuya?.groups ?? []).compactMap(\.room) }

    // MARK: - State

    func deviceModel(_ row: DeviceRow) -> DeviceModel? { tuya?.model(for: row) }

    /// Nil when the item has no on/off state to claim (several controls, no spec, a value that is not
    /// live right now: unknown or "was on", or no controllable light). For a Tuya device only a
    /// live value counts (PowerKnowledge), so counts and "On now" never include a stale "on".
    func isOn(_ item: HomeItem) -> Bool? {
        switch item {
        case .device(let row):
            return deviceModel(row)?.anyOn
        case .lights(let group):
            return group.controllable.isEmpty ? nil : group.isOn
        case .speaker(let record):
            return speakers.isOn(record.id)
        case .cast:
            // A Cast speaker has no power state: never counted as on, never switched.
            return nil
        }
    }

    /// The item's own power, without a fan's light: what the voice and scenes switch and report.
    func powerIsOn(_ item: HomeItem) -> Bool? {
        if case .device(let row) = item { return deviceModel(row)?.isOn }
        return isOn(item)
    }

    func isBusy(_ item: HomeItem) -> Bool {
        switch item {
        case .device(let row): return deviceModel(row)?.isBusy ?? false
        case .lights: return briturn.powerBlocked
        case .speaker(let record): return speakers.isBusy(record.id)
        case .cast(let record): return casts.isBusy(record.id)
        }
    }

    /// Off for certain, a fan's own light included: one with no current reading may be on.
    func isAllOff(_ item: HomeItem) -> Bool {
        if case .device(let row) = item, deviceModel(row)?.ownLightIsUnknown == true { return false }
        return isOn(item) == false
    }

    /// Tuya devices and speakers count 1 each; a Briturn group counts its lights.
    /// With `powerOnly` a fan is judged by its own power, not its light: whether a room was turned on.
    func counts(_ items: [HomeItem], powerOnly: Bool = false) -> (on: Int, total: Int) {
        var on = 0, total = 0
        for item in items {
            switch item {
            case .device, .speaker, .cast:
                if let state = powerOnly ? powerIsOn(item) : isOn(item) { total += 1; if state { on += 1 } }
            case .lights(let group):
                // Every light of the group counts toward the total (one with no reading counts as
                // not on), so "1 of 2 on" matches the lights the group really has.
                total += group.rows.count
                on += group.onCount
            }
        }
        return (on, total)
    }

    var onNowItems: [HomeItem] { allItems.filter { isOn($0) == true } }

    var onCount: Int { onNowItems.count }

    // MARK: - Actions

    /// The one place a power write starts. It fails closed: turning a Keep-on item off is refused
    /// (returns false, nothing sent) unless the caller is the user's own confirmation
    /// (`overridingKeepOn`). Turning on is never blocked. Off takes a fan's light with it, except with
    /// `powerOnly`: "turn off the fan", said or in a scene, leaves the light alone.
    @discardableResult
    func setOn(_ item: HomeItem, _ value: Bool, overridingKeepOn: Bool = false, powerOnly: Bool = false) async -> Bool {
        if !value, !overridingKeepOn, isKeptOn(item) { return false }
        switch item {
        case .device(let row):
            if value || powerOnly { await deviceModel(row)?.setPower(value) } else { await deviceModel(row)?.setAllOff() }
        case .lights(let group): await briturn.set(group, to: value)
        case .speaker(let record): await speakers.setPower(record.id, value)
        case .cast: break   // no power state to set
        }
        return true
    }

    /// A switch the user made from a tile or its control card, with how it ended. Tiles and the card
    /// drive their haptics from this, never from the tap. `serial` makes every switch a new value.
    struct SwitchEvent: Equatable {
        let serial: Int
        let key: String
        let succeeded: Bool
    }

    /// The latest tile or card switch; nil until one is made.
    @Published private(set) var lastSwitch: SwitchEvent?

    /// A switch started by the user from a tile or its card. Goes through `setOn` (so Keep on is
    /// still refused unless `overridingKeepOn`), then reads the item again: it worked when it now
    /// reads as `value`. A refused switch leaves `lastSwitch` alone (nothing was tried).
    func userSwitch(_ item: HomeItem, _ value: Bool, overridingKeepOn: Bool = false) async {
        guard await setOn(item, value, overridingKeepOn: overridingKeepOn) else { return }
        let current = self.item(key: item.key) ?? item
        lastSwitch = SwitchEvent(serial: (lastSwitch?.serial ?? 0) + 1, key: item.key, succeeded: isOn(current) == value)
    }

    /// Moves a Cast speaker to a Tuya room (nil: its own entry in the Rooms tab).
    func setRoom(of cast: CastSpeakerRecord, to room: String?) {
        casts.update(cast.id, room: room ?? "")
    }

    /// Moves a speaker to a Tuya room (nil: its own entry in the Rooms tab).
    func setRoom(of speaker: KEFSpeakerRecord, to room: String?) {
        speakers.update(speaker.id, room: room ?? "")
    }

    /// One switch for a whole room: every switchable Tuya device and speaker
    /// that is not already there, and each controllable group. Briturn ignores
    /// overlapping sends, so groups go one after another while Tuya and the
    /// speakers run alongside. Turning off skips the Keep-on items (`keptNames` tells which stay on).
    /// False when an off was stopped before anything was sent.
    @discardableResult
    func setRoom(_ room: HomeRoom, to value: Bool) async -> Bool {
        // An explicit on or off tries every device that is not live at that value, an unconfirmed one included.
        var devices = (room.devices.map(HomeItem.device) + room.speakers.map(HomeItem.speaker))
            .filter { item in
                // On starts a fan whose light is on already; off takes both.
                if case .device = item { return canSetPower(item) && (value ? powerIsOn(item) != true : !isAllOff(item)) }
                // A speaker in mid-change still reads as it was before: the room's command follows that change.
                return isOn(item) == !value || isBusy(item)
            }
        var groups = room.groups.filter { !$0.controllable.isEmpty }
        if !value {
            // `devices` was chosen before this wait, so one turned on during it stays on.
            guard await latestKeepOn() else { return false }
            devices = offSelection(devices).toSwitch
            groups = groups.filter { !isKeptOn(.lights($0)) }
        }
        let targets = devices, lights = groups
        await BackgroundTime.finishing {
            async let devicesDone: Void = self.setDevices(targets, to: value)
            for group in lights where !Task.isCancelled {
                await self.briturn.set(self.briturn.groups.first { $0.id == group.id } ?? group, to: value)
            }
            await devicesDone
        }
        return true
    }

    /// A room's devices and speakers at the same time, except that an off reaches the plugs once the speakers
    /// are off: a speaker may get its power from one of them.
    private func setDevices(_ items: [HomeItem], to value: Bool) async {
        let speakers = items.filter { if case .speaker = $0 { return true } else { return false } }
        guard !value, !speakers.isEmpty else { return await setTogether(items, to: value) }
        let others = items.filter { if case .speaker = $0 { return false } else { return !isPlug($0) } }
        async let othersDone: Void = setTogether(others, to: value)
        await setTogether(speakers, to: value)
        if !Task.isCancelled { await setTogether(items.filter(isPlug), to: value) }
        await othersDone
    }

    private func setTogether(_ items: [HomeItem], to value: Bool) async {
        await withTaskGroup(of: Void.self) { group in
            for item in items { group.addTask { await self.setOn(item, value) } }
        }
    }

    private func isPlug(_ item: HomeItem) -> Bool {
        if case .device(let row) = item { return GlowTheme.metrics.allOff.plugCategories.contains(row.device.category) }
        return false
    }

    /// "Turn all off": one after another, the speakers late (a speaker's power change waits for its readback)
    /// and the plugs, which may power them, last. One marked Keep on elsewhere since `items` were chosen stays on.
    func turnAllOff(_ items: [HomeItem]) async {
        let ordered = items.filter { !isPlug($0) } + items.filter(isPlug)
        sync?.requestArrived()
        guard await latestKeepOn() else { return }
        await BackgroundTime.finishing {
            for item in ordered where !Task.isCancelled { await self.setOn(item, false) }
        }
    }

    func isOn(_ room: HomeRoom) -> Bool { counts(room.items).on > 0 }

    func canSwitch(_ room: HomeRoom) -> Bool { counts(room.items).total > 0 }

    func isBusy(_ room: HomeRoom) -> Bool { room.items.contains { isBusy($0) } }
}
