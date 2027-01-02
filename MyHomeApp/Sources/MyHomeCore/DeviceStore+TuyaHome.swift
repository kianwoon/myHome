// How the Mac window reads plain Tuya devices (design sections 3 to 5): one on/off rule, one tap rule
// and one status line, all through the shared reach model. These live here, not in the views, so
// they are tested and every reader (tile, row, panel, counts, Turn off all, menu bar) agrees.
import Foundation
import HomeReach

/// The status line of a plain Tuya tile.
public enum TuyaTileStatus: Equatable {
    /// A complete line: Checking…, No response, Quiet · 25 Feb.
    case words(String)
    /// The power as the model may claim it (On, Off, Was on · 3 days ago, Unknown); `live` is true for a
    /// confirmed value, which is when the tile may add its extras (watts, speed).
    case power(String, live: Bool)
}

extension DeviceStore {
    /// One rule for on / off, shared by every page and the sort order. A plain Tuya device counts as on
    /// only while its on is live; unknown is not off and a stale "on" is not on (R5).
    public func homeIsOn(_ device: Device) -> Bool {
        if isCast(device) || device.kind == .curtain { return false }  // curtains have no on/off
        // A ceiling fan is on while its light is, even with the fan off.
        if isPlainTuya(device) { return tuyaPower(device).countsAsOn || ownLightIsOn(device) }
        if isKEF(device) { return kefPower(for: device) == true }
        if isOn[device.id] == true { return true }
        return briturnStatus[device.id]?.on == true
    }

    /// Whether "Turn Room Off" sends an Off to the device: whatever is on, a KEF speaker that may be waking
    /// (it reads as standby until that change ends), and a plain Tuya device with a power switch whose value
    /// is not confirmed (unknown or "was"). An explicit Off is safe for it and is the point; a device that is
    /// live off is already off.
    public func homeTurnsOffWithRoom(_ device: Device) -> Bool {
        if homeIsOn(device) { return true }
        if let pending = kefReading(for: device)?.pending { return !pending.isDisjoint(with: [.power, .input]) }
        guard isPlainTuya(device), tuyaHasPower(device) else { return false }
        // A device whose spec is known and has no power switch (a sensor) is never written to.
        if let spec = device.spec, spec[tuyaPowerDp(device)] == nil { return false }
        return tuyaPower(device).countsAsUnknown || ownLightIsUnknown(device)
    }

    /// True when dp 1 is a power switch: not a curtain (its dp 1 is an action) and not declared as another type.
    public func tuyaHasPower(_ device: Device) -> Bool {
        guard device.kind != .curtain else { return false }
        guard let first = device.spec?[tuyaPowerDp(device)] else { return true }
        return first.type.lowercased() == "boolean"
    }

    /// True when the power of this device is not a confirmed value (counted as "unknown", never as off).
    public func homePowerIsUnknown(_ device: Device) -> Bool {
        // A fan whose light is on counts as on, so not as unknown too.
        guard isPlainTuya(device), tuyaHasPower(device), !ownLightIsOn(device) else { return false }
        return tuyaPower(device).countsAsUnknown
    }

    /// How many of the devices have a power that is not confirmed.
    public func homeUnknownCount(_ devices: [Device]) -> Int {
        devices.filter { homePowerIsUnknown($0) }.count
    }

    /// "2 unknown" for a header; nil when none is unknown.
    public func homeUnknownText(_ devices: [Device]) -> String? {
        reachPresenter.unknownCount(homeUnknownCount(devices))?.string
    }

    /// What a click on the tile's icon does: a plain Tuya device toggles only while its value is live,
    /// otherwise the click selects the tile and opens its panel (never a blind toggle, R4).
    public func tileIconToggles(_ device: Device) -> Bool {
        guard isPlainTuya(device) else { return true }
        return tuyaPower(device).tileTapAction == .toggle || ownLightIsOn(device)
    }

    /// "Light on" for a fan that is off, or not known, while its own light is on; nil otherwise. The
    /// tile and the menu bar row both say it in place of the power words.
    public func onlyLightOnText(_ device: Device) -> String? {
        ownLightIsOn(device) && !tuyaPower(device).countsAsOn ? "Light on" : nil
    }

    /// The tile's status line (R5, section 4).
    public func tuyaTileStatus(_ device: Device) -> TuyaTileStatus {
        guard let settings = reachSettings else { return .power(ReachText(.unknown).string, live: false) }
        let facts = reachFacts(for: device)
        let now = tuyaReach.now()
        let assessment = ReachAssessment(facts, now: now, settings: settings)
        switch assessment.state {
        case .checking, .notResponding, .goneQuiet:
            return .words(reachPresenter.tileStatus(facts, now: now, settings: settings).string)
        case .readyLAN, .readyCloud, .nearby:
            return .power(reachPresenter.powerLine(assessment.power, now: now).string, live: assessment.power.isLive)
        }
    }

    /// The panel's one status line: Connected · home Wi‑Fi, Not responding, Last report 25 Feb, Checking…
    public func tuyaPageStatus(_ device: Device) -> String? {
        guard let settings = reachSettings else { return nil }
        return reachPresenter.pageStatus(reachFacts(for: device), now: tuyaReach.now(), settings: settings).string
    }

    /// The Connection section's fact lines (Home Wi‑Fi, Cloud, Bluetooth), only the facts the Mac has.
    public func tuyaFactLines(_ device: Device) -> [String] {
        reachPresenter.factLines(reachFacts(for: device), now: tuyaReach.now()).map { $0.string }
    }

    /// True while the Connection section is shown collapsed to one line (the device is ready).
    public func tuyaConnectionIsReady(_ device: Device) -> Bool {
        reachAssessment(for: device)?.state.isReady ?? false
    }

    /// The "What to try" lines for a device that is not ready. Bluetooth reach is "about one room", but
    /// "move closer" is for a phone: a Mac does not move, so it is not offered here.
    public func tuyaWhatToTry(_ device: Device) -> [String] {
        guard let assessment = reachAssessment(for: device), !assessment.state.isReady else { return [] }
        return [ReachText(.tryUsePhone), ReachText(.tryRejoin)].map { $0.string }
    }

    /// True when the panel offers Hide from Home: the device has gone quiet (S5).
    public func offersHideFromHome(_ device: Device) -> Bool {
        reachAssessment(for: device)?.state == .goneQuiet
    }

    /// The same rows with the quiet devices moved to the end, each part in its own order, so a
    /// room's live devices come first. A device that wakes goes back to its place by itself.
    public func quietLast(_ entries: [HomeEntry]) -> [HomeEntry] {
        entries.filter { !isQuiet($0) } + entries.filter { isQuiet($0) }
    }

    /// True for a device row whose device has gone quiet (S5); a room page dims it.
    public func isQuiet(_ entry: HomeEntry) -> Bool {
        guard case .device(let device) = entry else { return false }
        return reachAssessment(for: device)?.state == .goneQuiet
    }

    /// True while a tap is in flight for the device ("Trying…").
    public func isTrying(_ device: Device) -> Bool { tuyaReach.trying.contains(device.id) }
}
