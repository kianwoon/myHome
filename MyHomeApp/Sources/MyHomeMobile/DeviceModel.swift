import Combine
import Foundation
import HomeReach
import PlugTimer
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
    /// Why the last command, rename or move failed; stands until the next one succeeds.
    @Published private var commandError: String?
    /// Why the last status or room list read failed; the next status read that answers clears it.
    @Published private var readError: String?
    /// The error to show: what the person asked for goes before a background read, except that
    /// "not confirmed", which the page does not print, never hides a read that failed since.
    var errorCode: String? {
        commandError == Self.notConfirmedCode ? readError ?? commandError : commandError ?? readError
    }
    /// A dp with a write in flight, nil when none. Gates a new power toggle; the dp rows do not use it.
    @Published private(set) var busyDp: String?
    /// Order of writes; `latestWrite` holds each in-flight dp's newest one.
    private var writeSeq = 0
    private var latestWrite: [String: Int] = [:]
    /// What each dp was last written and when, kept after the write ended (a running countdown is judged by it).
    private var lastWrite: [String: (value: TuyaJSON, at: Date)] = [:]
    /// In-flight dps written by the brightness bar, and dps whose value was last read from the
    /// device while a path to it was live (not one the cloud kept).
    private var litWrites: Set<String> = []
    private var liveDps: Set<String> = []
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

    // MARK: Reach facts (docs/reachability-design.md section 2). `reachFacts()` turns them into the
    // shared model's input; nothing here decides a state.
    /// The cloud's last report from the device (`dpMaxTime` of the device list) and the power value
    /// that list kept with it.
    @Published private(set) var listLastReport: Date?
    @Published private(set) var listKeptPower: Bool?
    /// The power value this app read from the cloud while it listed the device online, and when.
    @Published private(set) var cloudReadPower: Bool?
    @Published private(set) var cloudReadAt: Date?
    /// The last power value this app read itself over Bluetooth, with its time.
    @Published private(set) var ourRead: OurRead? { didSet { scheduleLiveValueExpiry() } }
    /// Fires when the Bluetooth read above ages out, so every view of this device redraws then.
    private var liveValueExpiry: Task<Void, Never>?
    /// When a power write went out and was never confirmed: the value is unknown until a newer one arrives.
    @Published private(set) var unconfirmedWriteAt: Date?
    /// When the last tap or Check again found nothing reachable.
    @Published private(set) var lastProbeFailedAt: Date?
    /// A page opening or Check again is reading the device now (never the background refresh).
    @Published private(set) var probing = false
    /// A power write is in flight: the control shows "Trying…" (bounded by `reach.tapBudgetSeconds`).
    @Published private(set) var trying = false
    /// How the last power tap ended; nil while none was made or one is running.
    @Published private(set) var tapResult: TapOutcome?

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

    /// Reads the device. `bluetoothRead` is true only for what the person asked for (a page opening,
    /// Check again): the background refresh never connects over Bluetooth (R7), so for a device the
    /// cloud lists offline it reads nothing and leaves the last values as they were.
    func load(bluetoothRead: Bool = false) async {
        // Bluetooth reachability first, so an offline (off-network) device shows it is locally
        // controllable without waiting out the cloud status timeout. The green line must not
        // overstate: a write needs the product spec to map the dp, so require a spec too.
        let reachable = await bluetooth?.reachable(row.device) ?? false
        bleReachable = row.spec != nil && reachable
        await readWifiState()
        await readStatus(bluetoothRead: bluetoothRead)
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

    /// True when "Connect to Wi-Fi" applies: configured, and either the reach model says the device is
    /// nearby over Bluetooth with a Wi-Fi to join (`ReachFacts.offersConnectToWifi`), or it is in
    /// Bluetooth range and the cloud's Wi-Fi flag says it is not on Wi-Fi.
    var canConnectWifi: Bool {
        guard bluetooth != nil, settings.wifiConnect != nil else { return false }
        return reachFacts().offersConnectToWifi(state: reach.state) || (bleReachable && wifiEnabled == false)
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
        clearErrors()
        await onRenamed()
        return true
    }

    /// The home refresh hands in the cloud's online flag and the time the app last saw the device online.
    func updateLink(online: Bool?, lastSeen: Date?) {
        if cloudOnline != online {
            // What was read before it dropped offline is no longer current.
            if online == false { liveDps = [] }
            cloudOnline = online
        }
        if lastSeenOnline != lastSeen { lastSeenOnline = lastSeen }
    }

    /// Everything this phone knows about the device's reach, as the shared model's input. The iPhone
    /// has no home-Wi-Fi path, so the LAN facts stay empty. Whether the device is Bluetooth-only is not
    /// known for a Tuya row (no source in the cloud list or the spec), so it is not claimed.
    func reachFacts() -> ReachFacts {
        // A read of the cloud's own status while it lists the device online is newer than the list.
        let readLive = cloudOnline == true && cloudReadAt != nil
        var lastReport = listLastReport
        if readLive, let read = cloudReadAt { lastReport = max(listLastReport ?? read, read) }
        return ReachFacts(
            hasLANPath: false, cloudOnline: cloudOnline, cloudLastReport: lastReport,
            bluetoothHeardAt: bluetooth.flatMap { $0.lastHeard[row.device.uuid] },
            ourRead: ourRead, cloudKeptPower: readLive ? (cloudReadPower ?? listKeptPower) : listKeptPower,
            probing: probing, lastProbeFailedAt: lastProbeFailedAt, unconfirmedWriteAt: unconfirmedWriteAt,
            hasBluetooth: bluetooth != nil && !row.device.uuid.isEmpty && !row.device.key.isEmpty)
    }

    /// The thresholds of the reach model (from the plist's `reach` section).
    var reachSettings: ReachSettings { settings.reach }

    /// The device's reach state and what it may claim about its power, now.
    var reach: ReachAssessment { ReachAssessment(reachFacts(), now: Date(), settings: settings.reach) }

    /// A live Bluetooth value ages out `bluetoothValueFreshSeconds` after the read, and nothing else changes
    /// then: announce it, so the switch redraws into Turn on / Turn off instead of staying as drawn.
    private func scheduleLiveValueExpiry() {
        liveValueExpiry?.cancel()
        liveValueExpiry = nil
        guard let read = ourRead, read.via == .bluetooth else { return }
        let delay = read.at.addingTimeInterval(settings.reach.bluetoothValueFreshSeconds).timeIntervalSinceNow
        guard delay > 0 else { return }
        liveValueExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.objectWillChange.send()
        }
    }

    /// A page opening: refreshes what this phone hears, then reads the device (over Bluetooth too,
    /// for a device the cloud lists offline that was heard). Reads "Checking…" only while the device
    /// is not ready, so a live switch does not flicker.
    func openPage() async {
        let ready = reach.state.isReady
        if !ready { probing = true }
        defer { probing = false }
        await bluetooth?.refreshNearby(devices: [row.device])
        await load(bluetoothRead: true)
    }

    /// Check again: asks the cloud (a fresh device list: online flag, last report, kept value), then reads the
    /// device over Bluetooth when it was heard. If neither found it, the hold on "nearby" ends (R6).
    func checkAgain() async {
        guard !probing else { return }
        probing = true
        defer { probing = false }
        let started = Date()
        await bluetooth?.refreshNearby(devices: [row.device])
        await onRenamed()
        await load(bluetoothRead: true)
        let readOverBluetooth = ourRead.map { $0.at >= started } ?? false
        if cloudOnline != true, !readOverBluetooth { lastProbeFailedAt = Date() } else { lastProbeFailedAt = nil }
    }

    /// The home refresh hands in what the device list said: the last report and the kept power value.
    /// A nil entry (the list had none, or the refresh failed) leaves what was known.
    func updateCloudList(_ state: TuyaCloudListState?) {
        guard let state else { return }
        if listLastReport != state.lastReport { listLastReport = state.lastReport }
        let kept = powerControl.flatMap { state.dps[$0.dpId]?.boolValue }
        if listKeptPower != kept { listKeptPower = kept }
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
            // Leaving the page cancels this read: not a failure to show.
            if !Task.isCancelled { readError = shownCode(error) }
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
        clearErrors()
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

    /// Writes one writable dp and says how it ended (R4a), or nil when a newer write to the same dp
    /// took over. A nearby device is tried over Bluetooth first: when it reports the new value itself,
    /// that is the confirmation. A Bluetooth write that went out unconfirmed is "sent, not confirmed":
    /// the asked-for value is never shown. Every other path (no Bluetooth route, not nearby, any
    /// Bluetooth failure) goes on to the cloud: the value is published, then confirmed against the
    /// cloud (whose status lags a publish by a few seconds). A cloud-offline device that never
    /// shows the value counts as "didn't respond", not "sent". The whole tap is held to
    /// `reach.tapBudgetSeconds`.
    ///
    /// Controls stay usable while a write is confirming (a curtain's Stop must work while its
    /// Open is still being checked). A newer write to the same dp supersedes the older one: the
    /// older stops confirming and never resends its value. Sends go out in the order they were made.
    ///
    /// `onlyWhileOn` is a light's switch dp (the brightness bar): the device is read first and the
    /// value goes out only if the switch reads on, and is resent only while it still does. A switch
    /// that reads off ends it with nil; a device that does not answer, with `.didNotRespond`.
    @discardableResult
    func set(dpId: String, value: TuyaJSON, onlyWhileOn switchDp: String? = nil) async -> TapOutcome? {
        writeSeq += 1
        let seq = writeSeq
        latestWrite[dpId] = seq
        lastWrite[dpId] = (value, Date())
        if switchDp != nil { litWrites.insert(dpId) } else { litWrites.remove(dpId) }
        busyDp = dpId
        let isPower = dpId == powerControl?.dpId
        if isPower { tapResult = nil; trying = true }
        let deadline = Date().addingTimeInterval(settings.reach.tapBudgetSeconds)
        defer {
            if latestWrite[dpId] == seq { latestWrite[dpId] = nil; litWrites.remove(dpId); if isPower { trying = false } }
            busyDp = latestWrite.keys.first
        }
        // The check and the send share one place in the queue, so a switch-off sent before is seen.
        let first = await inOrder { () async -> FirstSend in
            if let switchDp, let refused = await self.refusal(toLight: switchDp) { return refused }
            return .sent(await self.send(dpId, value, cloudAfterUnconfirmed: true))
        }
        guard latestWrite[dpId] == seq else { return nil }
        let sent: SendResult
        switch first {
        case .sent(let result): sent = result
        case .notLit: return nil
        case .noAnswer: return .didNotRespond(tried: [cloudOnline == false ? .bluetooth : .cloud])
        }
        var attempts = sent.attempts
        if sent.bluetoothConfirmed {
            clearErrors()
            liveDps.insert(dpId)
            dpValues[dpId] = value
        } else if let error = sent.cloudError {
            // Nothing the cloud took: its error shows unless the device did get the write over Bluetooth.
            if !attempts.contains(where: { $0.result == .writtenNotConfirmed }) { handle(error) }
            if cloudOnline != false { await readStatus(own: dpId) }
        } else {
            clearErrors()
            if cloudOnline != false { dpValues[dpId] = value }
            // A write the device never applied (a lost frame) reads back as the
            // old value: publish it again, up to the configured count. Every
            // writable dp is an absolute value, so a repeat is harmless.
            var resends = 0
            var confirmed = await confirm(dpId, value, seq: seq, deadline: deadline)
            while confirmed == .stillOld, resends < (settings.unconfirmedWriteRetries ?? 0), Date() < deadline,
                  switchDp.map(stillOn) ?? true {
                resends += 1
                if let error = await inOrder({ () async -> Error? in
                    // A switch-off queued meanwhile: the value is not sent again.
                    guard switchDp.map(self.stillOn) ?? true else { return nil }
                    return await self.publish(dpId, value)
                }) {
                    handle(error)
                    attempts.append(PathAttempt(path: .cloud, result: .failed))
                    break
                }
                guard latestWrite[dpId] == seq else { return nil }
                clearErrors()
                if cloudOnline != false { dpValues[dpId] = value }
                confirmed = await confirm(dpId, value, seq: seq, deadline: deadline)
            }
            guard latestWrite[dpId] == seq else { return nil }
            // Switched off while it was confirming: the level no longer matters, and is no failure.
            if confirmed != .confirmed, let switchDp, isWriting(switchDp) || values[switchDp] == false { return nil }
            if !attempts.contains(where: { $0.path == .cloud && $0.result == .failed }) {
                switch confirmed {
                case .confirmed: attempts.append(PathAttempt(path: .cloud, result: .confirmed))
                // A device the cloud lists offline never shows the value: nothing reached it.
                case .stillOld, .unread:
                    attempts.append(PathAttempt(path: .cloud, result: cloudOnline == false ? .failed : .writtenNotConfirmed))
                }
            }
        }
        let outcome = TapOutcome.decide(attempts)
        record(outcome, dpId: dpId, value: value, via: attempts)
        return outcome
    }

    /// Keeps what a finished write proved: a confirmed power value is a read (Bluetooth: our own,
    /// cloud: the kept value), an unconfirmed one makes the value unknown, a failed one ends the hold.
    private func record(_ outcome: TapOutcome, dpId: String, value: TuyaJSON, via attempts: [PathAttempt]) {
        let now = Date()
        let isPower = dpId == powerControl?.dpId
        switch outcome {
        case .done:
            lastProbeFailedAt = nil
            if isPower {
                unconfirmedWriteAt = nil
                if attempts.contains(where: { $0.path == .bluetooth && $0.result == .confirmed }) {
                    ourRead = OurRead(power: value.boolValue, at: now, via: .bluetooth)
                } else {
                    cloudReadPower = value.boolValue
                    cloudReadAt = now
                    // The cloud's newer confirmed value beats an older Bluetooth read, which would
                    // otherwise stay "live" for `bluetoothValueFreshSeconds` and show the old value.
                    ourRead = nil
                }
            }
        case .sentNotConfirmed:
            // The outcome of the write's own confirming reads, so a failed one is not told besides.
            readError = nil
            commandError = Self.notConfirmedCode
            if isPower { unconfirmedWriteAt = now }
        case .didNotRespond:
            lastProbeFailedAt = now
        }
        if isPower { tapResult = outcome }
    }

    /// True for an action dp (the plist's `actionCodes`): its options are momentary buttons.
    func isAction(_ control: DatapointControl) -> Bool {
        settings.home.actionCodes?[control.code] != nil
    }

    /// Writable datapoints that are settable values: the ones a schedule or scene can set. Auto-off is a
    /// standing setting of the plug, changed on its page only.
    var settableDatapoints: [DatapointControl] { writableDatapoints.filter { !isAction($0) && $0.kind != .autoOff } }

    /// The readable current value of the status dp configured for an action; nil when none.
    func actionStatus(for control: DatapointControl) -> String? {
        guard let code = settings.home.actionCodes?[control.code], !code.isEmpty,
              let status = datapoints.first(where: { $0.code == code }) else { return nil }
        return displayText(for: status)
    }

    /// Sends an action option once: Bluetooth, else one cloud publish. Never confirmed or resent
    /// (a repeat of "start" mid-way would restart the action, so a Bluetooth write that went out
    /// unconfirmed is not sent again over the cloud) and never kept as the shown value.
    /// Then the status is re-read on the confirm schedule so the action's status dp follows.
    func sendAction(dpId: String, value: TuyaJSON) async {
        let sent = await inOrder { await self.send(dpId, value, cloudAfterUnconfirmed: false) }
        if let error = sent.cloudError {
            handle(error)
            return
        }
        clearErrors()
        if sent.attempts.contains(where: { $0.result == .writtenNotConfirmed }) { commandError = Self.notConfirmedCode }
        for _ in 0..<settings.statusConfirmAttempts {
            do { try await Task.sleep(for: .seconds(settings.statusConfirmDelaySeconds)) } catch { return }
            await readStatus()
        }
    }

    /// How the first place in the send queue ended.
    private enum FirstSend {
        case sent(SendResult)
        /// The light's switch reads off, or is being written: nothing is sent.
        case notLit
        /// The device's switch could not be read: nothing is sent.
        case noAnswer
    }

    /// Reads the device now; nil when the light's switch reads on in that answer.
    private func refusal(toLight switchDp: String) async -> FirstSend? {
        guard !isWriting(switchDp) else { return .notLit }
        // With the cloud's online flag unknown, its status could be a kept value: not an answer.
        guard cloudOnline != nil, let read = await fetchValues(bluetoothRead: true) else { return .noAnswer }
        adopt(read, own: nil)
        guard !isWriting(switchDp) else { return .notLit }
        guard let on = read[switchDp]?.boolValue else { return .noAnswer }
        return on ? nil : .notLit
    }

    private func stillOn(_ switchDp: String) -> Bool { !isWriting(switchDp) && values[switchDp] == true }

    /// Whether a write to `dpId` is on its way.
    func isWriting(_ dpId: String) -> Bool { latestWrite[dpId] != nil }

    /// Whether a write other than the brightness bar's is on its way: a power tap waits for none of
    /// those, it queues behind the bar's send.
    var blocksPower: Bool { latestWrite.keys.contains { !litWrites.contains($0) } }

    /// A boolean dp's value only while it is current: the device is reachable now (cloud online, or a
    /// fresh Bluetooth read) and the value was read from it, not kept from before.
    func currentBool(_ dpId: String) -> Bool? {
        let heard = ourRead.map {
            $0.via == .bluetooth && Date().timeIntervalSince($0.at) <= settings.reach.bluetoothValueFreshSeconds
        } ?? false
        guard cloudOnline == true || heard, liveDps.contains(dpId) else { return nil }
        return values[dpId]
    }

    /// What one send did, path by path (only the paths actually tried).
    private struct SendResult {
        var attempts: [PathAttempt] = []
        /// The cloud refused the publish (nil: it took it, or it was not asked).
        var cloudError: Error?
        var bluetoothConfirmed = false
    }

    /// One send: Bluetooth when it takes the value, else the cloud. A Bluetooth write that went
    /// out unconfirmed goes on to the cloud only when `cloudAfterUnconfirmed` (an absolute value may
    /// be written twice; an action must not).
    private func send(_ dpId: String, _ value: TuyaJSON, cloudAfterUnconfirmed: Bool) async -> SendResult {
        var result = SendResult()
        if let bluetooth {
            switch await bluetooth.set(row.device, spec: row.spec, dpId: dpId, value: value) {
            case .confirmed:
                result.attempts.append(PathAttempt(path: .bluetooth, result: .confirmed))
                result.bluetoothConfirmed = true
                return result
            case .notConfirmed:
                result.attempts.append(PathAttempt(path: .bluetooth, result: .writtenNotConfirmed))
                if !cloudAfterUnconfirmed { return result }
            case .failed:
                result.attempts.append(PathAttempt(path: .bluetooth, result: .failed))
            case .notAttempted:
                break
            }
        }
        if let error = await publish(dpId, value) {
            result.cloudError = error
            result.attempts.append(PathAttempt(path: .cloud, result: .failed))
        }
        return result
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

    /// Re-reads the cloud status until it shows `value`; gives up after the configured attempts or
    /// when `deadline` (the tap budget) is reached, and shows the cloud's value. A device the cloud
    /// lists offline, or whose online state is not known, is never confirmed this way: its status is the
    /// value it kept, which may already equal the one asked for, so the answer is `.unread` at once.
    /// Stops quietly (`.unread`) once a newer write to the same dp has started.
    @discardableResult
    private func confirm(_ dpId: String, _ value: TuyaJSON, seq: Int, deadline: Date) async -> Confirmation {
        guard cloudOnline == true else { return .unread }
        var latest: [String: TuyaJSON]?
        for _ in 0..<settings.statusConfirmAttempts {
            guard Date() < deadline else { break }
            do { try await Task.sleep(for: .seconds(settings.statusConfirmDelaySeconds)) } catch { return .unread }
            guard latestWrite[dpId] == seq, let read = await fetchCloudValues(), latestWrite[dpId] == seq else { return .unread }
            latest = read
            if let current = read[dpId], took(dpId, sent: value, reported: current) {
                adopt(read, own: dpId)
                return .confirmed
            }
            dpValues.merge(read.filter { $0.key != dpId && latestWrite[$0.key] == nil }) { $1 }
        }
        guard let latest else { return .unread }
        adopt(latest, own: dpId)
        // A short countdown that may have ended is not sent again: that would switch the plug twice.
        if let reported = latest[dpId], let run = countdownRun(dpId, sent: value, reported: reported),
           Countdown.mayHaveEnded(sent: run.sent, reported: run.reported, elapsed: run.elapsed) { return .unread }
        return .stillOld
    }

    /// Whether the reported value shows that the device took the sent one. A countdown runs down from the
    /// moment it is set, so it may read lower by the time since its last write.
    private func took(_ dpId: String, sent: TuyaJSON, reported: TuyaJSON) -> Bool {
        guard let run = countdownRun(dpId, sent: sent, reported: reported) else { return reported.sameValue(as: sent) }
        return Countdown.shows(sent: run.sent, reported: run.reported, elapsed: run.elapsed)
    }

    /// A countdown's sent and reported seconds and the time since it was written; nil for any other dp, and
    /// when the last write was another value (its running down says nothing about this one).
    private func countdownRun(_ dpId: String, sent: TuyaJSON,
                              reported: TuyaJSON) -> (sent: Int, reported: Int, elapsed: TimeInterval)? {
        guard let control = datapoints.first(where: { $0.dpId == dpId }), case .number(let range) = control.kind,
              range.countdownRule(code: control.code) != nil,
              let write = lastWrite[dpId], write.value.sameValue(as: sent),
              let sentSeconds = sent.numberValue, let seconds = reported.numberValue else { return nil }
        return (Int(sentSeconds.rounded()), Int(seconds.rounded()), Date().timeIntervalSince(write.at))
    }

    /// Whether the value last read shows that the device took `value`, written earlier.
    func shows(dpId: String, value: TuyaJSON) -> Bool {
        dpValues[dpId].map { took(dpId, sent: value, reported: $0) } ?? false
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

    private func readStatus(own: String? = nil, bluetoothRead: Bool = false) async {
        if let next = await fetchValues(bluetoothRead: bluetoothRead) { adopt(next, own: own) }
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

    /// Current values of the shown datapoints; nil when nothing was read (the cloud read failed,
    /// error recorded; or a cloud-offline device that no Bluetooth read was asked for or answered).
    /// The one read every caller uses (load, and the check after a write). The cloud keeps the
    /// last values a device sent before it went offline: they are not its state now (a fan
    /// switched off at the wall or by remote still reads "on"). So for a device the cloud calls
    /// offline the values are only what it reports itself over Bluetooth, and only when the person
    /// asked (`bluetoothRead`: R7, no background Bluetooth status reads); the kept value is a
    /// reach fact ("Was on · at last report"), not a read.
    private func fetchValues(bluetoothRead: Bool) async -> [String: TuyaJSON]? {
        if cloudOnline == false {
            // The cloud is not asked, so an earlier failure to read it no longer describes anything.
            readError = nil
            guard bluetoothRead, let read = await bluetooth?.status(row.device, spec: row.spec) else { return nil }
            let shown = Set(datapoints.map(\.dpId))
            ourRead = OurRead(power: powerControl.flatMap { read[$0.dpId]?.boolValue }, at: Date(), via: .bluetooth)
            tapResult = nil
            let current = read.filter { shown.contains($0.key) }
            liveDps = Set(current.keys)
            return current
        }
        guard let next = await fetchCloudValues() else { return nil }
        if cloudOnline == true {
            if let power = powerControl {
                cloudReadPower = next[power.dpId]?.boolValue
                cloudReadAt = Date()
            }
            // A cloud read of a device it lists online is newer than any Bluetooth read, and proves the
            // device answers: the last tap's "didn't respond" line no longer describes it.
            ourRead = nil
            tapResult = nil
        }
        return next
    }

    /// One cloud status read of the shown datapoints, whatever the cloud says about the device being
    /// online; nil (error recorded) when it fails.
    private func fetchCloudValues() async -> [String: TuyaJSON]? {
        do {
            let status = try await service.deviceStatus(deviceId: row.device.id)
            readError = nil
            var next: [String: TuyaJSON] = [:]
            for datapoint in datapoints {
                if let value = status[datapoint.dpId], !value.isNull { next[datapoint.dpId] = value }
            }
            await onSessionUsed()
            // A device the cloud calls offline gets its kept values here: those are not current.
            if cloudOnline != false { liveDps = Set(next.keys) }
            return next
        } catch {
            // A cancelled read (its refresh was replaced) is not a failure to show.
            if !Task.isCancelled { readError = shownCode(error) }
            return nil
        }
    }

    /// A command, rename or move failed.
    private func handle(_ error: Error) {
        if let code = shownCode(error) { commandError = code }
    }

    /// The code to show for a failure; nil for an expired session, which signs out instead.
    private func shownCode(_ error: Error) -> String? {
        guard ErrorText.isSession(error) else { return ErrorText.code(error) }
        onSessionExpired()
        return nil
    }

    /// The device took a command, or the cloud a rename or move: no earlier failure stands.
    private func clearErrors() {
        commandError = nil
        readError = nil
    }
}
