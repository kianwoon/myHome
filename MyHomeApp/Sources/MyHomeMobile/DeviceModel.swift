import Combine
import Foundation
import TuyaCloud

/// One boolean datapoint, derived purely from the product spec.
struct BooleanControl: Identifiable, Equatable {
    let dpId: String
    let code: String
    /// False only when the product spec marks the dp read-only.
    let writable: Bool
    var id: String { dpId }
}

/// Controls and live values for one device. Which dps are controls, and what
/// kind, comes only from the product spec; nothing is named here.
@MainActor
final class DeviceModel: ObservableObject {
    /// Spec type name the TuyaCloud library normalises booleans to.
    static let booleanType = "Boolean"
    /// Shown when the cloud never reported the value that was sent.
    static let notConfirmedCode = "STATE_NOT_CONFIRMED"

    /// Latest value of every shown datapoint, by dp id.
    @Published private(set) var dpValues: [String: TuyaJSON] = [:]
    @Published private(set) var errorCode: String?
    /// A dp with a write in flight, nil when none. Gates a new power toggle; the dp rows do not use it.
    @Published private(set) var busyDp: String?
    /// Order of writes; `latestWrite` holds each in-flight dp's newest one.
    private var writeSeq = 0
    private var latestWrite: [String: Int] = [:]
    /// The last queued send, so sends reach the device in the order they were made.
    private var sendQueue: Task<Void, Never>?
    /// The shown name; starts at the listed name and follows a successful rename, so the title
    /// updates without waiting for a home refresh.
    @Published private(set) var deviceName: String
    /// True when a command would go over Bluetooth right now (nearby, keys on hand). Refreshed on
    /// `load`: a cloud-"offline" device that is in range is still controllable, and this says so.
    @Published private(set) var bleReachable = false
    /// The device's room name from the home's room map; nil when no room claims it. Follows a
    /// successful move at once, and a home refresh after that.
    @Published private(set) var roomName: String?
    /// Rooms a move can target, loaded once on first need (nil until then).
    @Published private(set) var rooms: [TuyaRoom]?
    @Published private(set) var moving = false
    /// The cloud's `meta.wifiEnable` for this device, read on `load` while it is Bluetooth-reachable
    /// and the plist has `wifiConnect`; nil = unknown (or not asked), which hides "Connect to Wi-Fi".
    @Published private(set) var wifiEnabled: Bool?
    /// What the latest home refresh said about the device: online in the cloud (nil = not known),
    /// and when the app last saw it online (nil when it never did). Kept here because `row` is
    /// fixed when the model is built.
    @Published private(set) var cloudOnline: Bool?
    @Published private(set) var lastSeenOnline: Date?

    let row: DeviceRow
    /// Every shown datapoint (boolean, enum, value, read-only text), by dp id.
    @Published private(set) var datapoints: [DatapointControl]
    /// The owner's own dp names are asked for once per model.
    private var ownerNamesLoaded = false
    private var ownerNames: [String: String] = [:]
    /// Translates schema names the phone's language cannot read; nil = labels fall back to the code.
    let translator: DatapointNameTranslator?
    private var translationSync: AnyCancellable?
    let controls: [BooleanControl]
    /// The control that means "power" under the configured rule; nil when there is none.
    let powerControl: BooleanControl?
    /// Enum pickers with at most this many options render segmented.
    let segmentedPickerMaxOptions: Int
    private let service: CloudService
    private let settings: AppSettings
    private let onSessionExpired: () -> Void
    private let onSessionUsed: () async -> Void
    /// Called after a successful rename or room move so the home list picks up the change.
    private let onRenamed: () async -> Void
    /// Bluetooth route; nil when the plist has no `tuyaBLE` section (cloud only).
    private let bluetooth: TuyaBLERoute?

    init(row: DeviceRow, service: CloudService, settings: AppSettings,
         onSessionExpired: @escaping () -> Void, onSessionUsed: @escaping () async -> Void,
         onRenamed: @escaping () async -> Void = {},
         bluetooth: TuyaBLERoute? = nil, roomName: String? = nil,
         translator: DatapointNameTranslator? = nil) {
        self.translator = translator
        self.bluetooth = bluetooth
        self.onRenamed = onRenamed
        self.roomName = roomName
        self.deviceName = row.device.name
        self.row = row
        self.service = service
        self.settings = settings
        self.onSessionExpired = onSessionExpired
        self.onSessionUsed = onSessionUsed
        self.datapoints = DatapointControl.datapoints(
            from: row.spec, codeNames: settings.home.datapointNames ?? [:],
            translations: translator?.translations ?? [:])
        self.segmentedPickerMaxOptions = settings.segmentedPickerMaxOptions
        self.controls = Self.controls(from: row.spec)
        self.powerControl = settings.home.primaryPowerRule.pick(from: controls)
        // `$translations` emits before the change lands, so the new value comes from the emission.
        translationSync = translator?.$translations.dropFirst().sink { [weak self] translations in
            self?.rebuildDatapoints(translations: translations)
        }
    }

    /// Relabels the datapoints from the current names and the given translations (re-publishes).
    private func rebuildDatapoints(translations: [String: String]) {
        let next = DatapointControl.datapoints(
            from: row.spec, codeNames: settings.home.datapointNames ?? [:], ownerNames: ownerNames,
            translations: translations)
        if next != datapoints { datapoints = next }
    }

    /// Asks the translator for the schema names that still show as the code: foreign names no
    /// plist or owner name already replaces.
    private func requestTranslations() {
        translator?.request(untranslatedNames)
    }

    /// This device's schema names the phone cannot read that no plist or owner name replaces,
    /// sorted: the names a translation would relabel.
    var untranslatedNames: [String] {
        guard let spec = row.spec else { return [] }
        let codeNames = settings.home.datapointNames ?? [:]
        return Set(spec.spec.compactMap { dpId, dp in
            codeNames[dp.code] == nil && ownerNames[dpId] == nil ? dp.foreignName() : nil
        }).sorted()
    }

    static func controls(from spec: TuyaProductSpec?) -> [BooleanControl] {
        guard let spec = spec else { return [] }
        return spec.spec
            .filter { $0.value.type.caseInsensitiveCompare(booleanType) == .orderedSame }
            .map { BooleanControl(dpId: $0.key, code: $0.value.code, writable: $0.value.isWritable) }
            .sorted { $0.dpId.localizedStandardCompare($1.dpId) == .orderedAscending }
    }

    /// Boolean values by dp id: the bool view of `dpValues` for the power path.
    var values: [String: Bool] { dpValues.compactMapValues(\.boolValue) }

    /// The datapoint holding the battery level: the first configured battery code the spec has
    /// as a number with a usable range; nil for a device without one.
    var batteryDatapoint: DatapointControl? {
        for code in settings.home.batteryCodes ?? [] {
            if let match = datapoints.first(where: { $0.code == code }), case .number = match.kind { return match }
        }
        return nil
    }

    /// Battery level as a fraction of full (0...1), from the dp's own range; nil when the device
    /// has no battery datapoint or no reading yet.
    var batteryLevel: Double? {
        guard let datapoint = batteryDatapoint, case .number(let range) = datapoint.kind,
              range.max > range.min, let raw = dpValues[datapoint.dpId]?.numberValue else { return nil }
        return min(max((raw - Double(range.min)) / Double(range.max - range.min), 0), 1)
    }

    /// Why the control list is empty (spec not loaded vs. nothing to show).
    var emptyMessage: String {
        String(localized: row.spec == nil ? "device.empty.nospec" : "device.empty.nocontrols")
    }

    func load() async {
        // Bluetooth reachability first, so an offline (off-network) device shows it is locally
        // controllable without waiting out the cloud status timeout. The green line must not
        // overstate: a write needs the product spec to map the dp, so require a spec too.
        let reachable = await bluetooth?.reachable(row.device) ?? false
        bleReachable = row.spec != nil && reachable
        await readWifiState()
        await readStatus()
        await loadOwnerNames()
        requestTranslations()
    }

    /// Relabels the datapoints with the names the owner set in the Tuya app. Cosmetic: a failure
    /// keeps the schema labels and is not shown as an error.
    private func loadOwnerNames() async {
        guard !ownerNamesLoaded, row.spec != nil else { return }
        guard let names = try? await service.deviceDatapointNames(deviceId: row.device.id) else { return }
        ownerNamesLoaded = true
        guard !names.isEmpty else { return }
        ownerNames = names
        rebuildDatapoints(translations: translator?.translations ?? [:])
    }

    /// True when "Connect to Wi-Fi" applies: in Bluetooth range, configured, and the device is not
    /// on Wi-Fi: the cloud's Wi-Fi flag says so, or (a device whose record has no such flag) the
    /// cloud lists it offline while it answers over Bluetooth. Both unknown hides it.
    var canConnectWifi: Bool {
        bleReachable && bluetooth != nil && settings.wifiConnect != nil && (wifiEnabled == false || cloudOnline == false)
    }

    /// A model for the Wi-Fi sheet; nil when the route or the `wifiConnect` settings are missing.
    /// When it finishes, the Wi-Fi flag is read again and the home list refreshed, so a device that
    /// came online loses its offline state at once.
    func makeWifiModel() -> WifiConnectModel? {
        guard let bluetooth, let wifi = settings.wifiConnect else { return nil }
        return WifiConnectModel(device: row.device, service: service, bluetooth: bluetooth, settings: wifi,
                                onSessionExpired: onSessionExpired,
                                onFinished: { [weak self] in
                                    await self?.readWifiState()
                                    await self?.onRenamed()
                                })
    }

    /// Reads `meta.wifiEnable` only while it matters. Never records an error: a failed read is "unknown".
    private func readWifiState() async {
        guard bleReachable, settings.wifiConnect != nil else { wifiEnabled = nil; return }
        wifiEnabled = try? await service.wifiEnabled(deviceId: row.device.id)
    }

    /// Renames the device upstream. Trims, ignores an empty or unchanged name. On success updates
    /// the shown name and asks the home list to refresh; on failure records the error code.
    @discardableResult
    func rename(to proposed: String) async -> Bool {
        let name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != deviceName else { return false }
        do {
            try await service.renameDevice(deviceId: row.device.id, name: name)
        } catch {
            handle(error)
            return false
        }
        deviceName = name
        errorCode = nil
        await onRenamed()
        return true
    }

    /// True when the cloud lists the device offline and it is not in Bluetooth range: the page then
    /// says when it was last seen and what to check.
    var isOffline: Bool { cloudOnline == false && !bleReachable }

    /// The home refresh hands in the cloud's online flag and the time the app last saw the device online.
    func updateLink(online: Bool?, lastSeen: Date?) {
        if cloudOnline != online { cloudOnline = online }
        if lastSeenOnline != lastSeen { lastSeenOnline = lastSeen }
    }

    /// The home refresh hands in the latest room map entry (a move made elsewhere shows up).
    func updateRoom(_ name: String?) {
        if roomName != name { roomName = name }
    }

    /// Loads the room choices once; a failure records the error code and leaves them nil.
    func loadRooms() async {
        guard rooms == nil else { return }
        do {
            rooms = try await service.rooms()
        } catch {
            handle(error)
        }
    }

    /// Moves the device into `room` upstream. Ignores the room it is already in. On success shows
    /// the new room and asks the home list to refresh; on failure records the error code.
    @discardableResult
    func move(to room: TuyaRoom) async -> Bool {
        guard room.name != roomName, !moving else { return false }
        moving = true
        defer { moving = false }
        do {
            try await service.moveDevice(deviceId: row.device.id, toRoom: room.id)
        } catch {
            handle(error)
            return false
        }
        roomName = room.name
        errorCode = nil
        await onRenamed()
        return true
    }

    /// A schedules model for this device, sharing its service and session handling.
    func makeScheduleModel() -> ScheduleModel {
        ScheduleModel(row: row, service: service, settings: settings,
                      onSessionExpired: onSessionExpired, onSessionUsed: onSessionUsed)
    }

    func set(_ control: BooleanControl, to value: Bool) async {
        await set(dpId: control.dpId, value: .bool(value))
    }

    /// Writes one writable dp. A nearby device is tried over Bluetooth first: when it reports
    /// the new value itself, that is the confirmation and the cloud is not touched. Otherwise
    /// (no Bluetooth route, not nearby, any Bluetooth failure) the value is published to the
    /// cloud, shown, then confirmed against the cloud (whose status lags a publish by a few seconds).
    ///
    /// Controls stay usable while a write is confirming (a curtain's Stop must work while its
    /// Open is still being checked). A newer write to the same dp supersedes the older one: the
    /// older stops confirming and never resends its value. Sends go out in the order they were made.
    func set(dpId: String, value: TuyaJSON) async {
        writeSeq += 1
        let seq = writeSeq
        latestWrite[dpId] = seq
        busyDp = dpId
        defer {
            if latestWrite[dpId] == seq { latestWrite[dpId] = nil }
            busyDp = latestWrite.keys.first
        }
        let sent = await inOrder { await self.send(dpId, value) }
        guard latestWrite[dpId] == seq else { return }
        switch sent {
        case .bluetooth:
            errorCode = nil
            dpValues[dpId] = value
            return
        case .failed(let error):
            handle(error)
            await readStatus(own: dpId)
            return
        case .cloud:
            break
        }
        errorCode = nil
        dpValues[dpId] = value
        // A write the device never applied (a lost frame) reads back as the
        // old value: publish it again, up to the configured count. Every
        // writable dp is an absolute value, so a repeat is harmless.
        var resends = 0
        while await confirm(dpId, value, seq: seq) == .stillOld, resends < (settings.unconfirmedWriteRetries ?? 0) {
            resends += 1
            if let error = await inOrder({ await self.publish(dpId, value) }) {
                handle(error)
                return
            }
            guard latestWrite[dpId] == seq else { return }
            errorCode = nil
            dpValues[dpId] = value
        }
    }

    /// True for an action dp (the plist's `actionCodes`): its options are momentary buttons.
    func isAction(_ control: DatapointControl) -> Bool {
        settings.home.actionCodes?[control.code] != nil
    }

    /// Writable datapoints that are settable values: the ones a schedule or scene can set.
    var settableDatapoints: [DatapointControl] { writableDatapoints.filter { !isAction($0) } }

    /// The readable current value of the status dp configured for an action; nil when none.
    func actionStatus(for control: DatapointControl) -> String? {
        guard let code = settings.home.actionCodes?[control.code], !code.isEmpty,
              let status = datapoints.first(where: { $0.code == code }) else { return nil }
        return displayText(for: status)
    }

    /// Sends an action option once: Bluetooth, else one cloud publish. Never confirmed or resent
    /// (a repeat of "start" mid-way would restart the action) and never kept as the shown value.
    /// Then the status is re-read on the confirm schedule so the action's status dp follows.
    func sendAction(dpId: String, value: TuyaJSON) async {
        if case .failed(let error) = await inOrder({ await self.send(dpId, value) }) {
            handle(error)
            return
        }
        errorCode = nil
        for _ in 0..<settings.statusConfirmAttempts {
            do { try await Task.sleep(for: .seconds(settings.statusConfirmDelaySeconds)) } catch { return }
            await readStatus()
        }
    }

    private enum Sent { case bluetooth, cloud, failed(Error) }

    /// One send: Bluetooth when it takes the value, else the cloud.
    private func send(_ dpId: String, _ value: TuyaJSON) async -> Sent {
        if await bluetooth?.set(row.device, spec: row.spec, dpId: dpId, value: value) == true { return .bluetooth }
        if let error = await publish(dpId, value) { return .failed(error) }
        return .cloud
    }

    /// One cloud publish; the error, or nil when the cloud took it.
    private func publish(_ dpId: String, _ value: TuyaJSON) async -> Error? {
        do {
            try await service.publishDPS(deviceId: row.device.id, dps: TuyaJSONObject([(dpId, value)]))
            return nil
        } catch {
            return error
        }
    }

    /// Runs `operation` after every send queued before it, so taps reach the device in order.
    private func inOrder<T>(_ operation: @escaping @MainActor () async -> T) async -> T {
        let previous = sendQueue
        let task = Task { @MainActor () -> T in
            await previous?.value
            return await operation()
        }
        sendQueue = Task { _ = await task.value }
        return await task.value
    }

    enum Confirmation: Equatable { case confirmed, stillOld, unread }

    /// Re-reads status until the cloud shows `value`; gives up after the
    /// configured attempts and shows the cloud's value with an error code.
    /// Stops quietly (`.unread`) once a newer write to the same dp has started.
    @discardableResult
    private func confirm(_ dpId: String, _ value: TuyaJSON, seq: Int) async -> Confirmation {
        var latest: [String: TuyaJSON]?
        for _ in 0..<settings.statusConfirmAttempts {
            do { try await Task.sleep(for: .seconds(settings.statusConfirmDelaySeconds)) } catch { return .unread }
            guard latestWrite[dpId] == seq, let read = await fetchValues(), latestWrite[dpId] == seq else { return .unread }
            latest = read
            if let current = read[dpId], current.sameValue(as: value) {
                adopt(read, own: dpId)
                return .confirmed
            }
            dpValues.merge(read.filter { $0.key != dpId && latestWrite[$0.key] == nil }) { $1 }
        }
        guard let latest else { return .unread }
        adopt(latest, own: dpId)
        errorCode = Self.notConfirmedCode
        return .stillOld
    }

    /// While the caller's task runs (the device page is open), re-reads status every
    /// `statusPollSeconds` when the device has an action with a status dp, so an action that takes
    /// a while (a curtain learning its track) shows its progress and result. Returns at once otherwise.
    func pollStatusWhileShown() async {
        guard writableDatapoints.contains(where: { actionStatus(for: $0) != nil }) else { return }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(settings.statusPollSeconds)) } catch { return }
            await readStatus()
        }
    }

    private func readStatus(own: String? = nil) async {
        if let next = await fetchValues() { adopt(next, own: own) }
    }

    /// Shows a cloud read, except that a dp with another write still in flight keeps the value
    /// just sent: the cloud lags a publish, and its old value would snap that control back.
    private func adopt(_ read: [String: TuyaJSON], own: String?) {
        var next = read
        for dpId in latestWrite.keys where dpId != own {
            if let sent = dpValues[dpId] { next[dpId] = sent }
        }
        dpValues = next
    }

    /// Current values of the shown datapoints; nil (error recorded) when the cloud read fails.
    /// The one read every caller uses (load, and the check after a write). The cloud keeps the
    /// last values a device sent before it went offline: they are not its state now (a fan
    /// switched off at the wall or by remote still reads "on"). So for a device the cloud calls
    /// offline the values are only what it reports itself over Bluetooth, else none ("Unknown").
    private func fetchValues() async -> [String: TuyaJSON]? {
        let shown = Set(datapoints.map(\.dpId))
        if cloudOnline == false {
            let read = await bluetooth?.status(row.device, spec: row.spec) ?? [:]
            return read.filter { shown.contains($0.key) }
        }
        do {
            let status = try await service.deviceStatus(deviceId: row.device.id)
            var next: [String: TuyaJSON] = [:]
            for datapoint in datapoints {
                if let value = status[datapoint.dpId], !value.isNull { next[datapoint.dpId] = value }
            }
            await onSessionUsed()
            return next
        } catch {
            handle(error)
            return nil
        }
    }

    private func handle(_ error: Error) {
        if ErrorText.isSession(error) { onSessionExpired() } else { errorCode = ErrorText.code(error) }
    }
}
