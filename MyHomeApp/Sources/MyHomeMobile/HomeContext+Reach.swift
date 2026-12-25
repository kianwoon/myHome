import Foundation
import HomeReach
import UIKit

/// How a Tuya device's reach shows on Home, Rooms and the card (docs/reachability-design.md). The
/// states, the words and the rules come from `HomeReach`; nothing here decides a state or writes a
/// sentence. Every reach question for a device goes through its `DeviceModel`, which holds the facts.
extension HomeContext {
    /// The glyph that goes beside a tile's status words.
    enum ReachGlyph: Equatable {
        case bluetooth
        case noSignal
    }

    /// The words every app shows come from one presenter, in the reader's locale and calendar.
    var reachPresenter: ReachPresenter { .onThisDevice }

    func reach(_ row: DeviceRow) -> ReachAssessment? { deviceModel(row)?.reach }

    /// The short status a Tuya tile shows when its reach decides it (Checking, Not responding, Quiet,
    /// a value or its "Was ..." form); nil for a row with no model.
    func reachTileStatus(_ row: DeviceRow) -> String? {
        guard let model = deviceModel(row) else { return nil }
        return reachPresenter.tileStatus(model.reachFacts(), now: Date(), settings: model.reachSettings).string
    }

    /// The glyph beside the tile's words: Bluetooth while the phone hears the device, no signal when
    /// it does not answer. Quiet and ready tiles have none.
    func reachGlyph(_ row: DeviceRow) -> ReachGlyph? {
        guard let state = reach(row)?.state else { return nil }
        switch state {
        case .nearby: return .bluetooth
        case .notResponding: return .noSignal
        case .checking, .readyLAN, .readyCloud, .goneQuiet: return nil
        }
    }

    /// True while the device's own reading can be trusted for values other than power (a position, a
    /// battery level): it is ready, or heard over Bluetooth.
    func hasLiveReading(_ row: DeviceRow) -> Bool {
        guard let state = reach(row)?.state else { return false }
        return state.isReady || state == .nearby
    }

    /// What a tap on the tile does (R4): a live value toggles, anything else opens the page.
    func tileTapAction(_ item: HomeItem) -> TileTapAction {
        if case .device(let row) = item {
            guard let model = deviceModel(row), model.powerControl != nil else { return .openDetails }
            // A fan's light that is live on can be switched off, whatever is known of the fan.
            return model.lightIsOn == true ? .toggle : model.reach.power.tileTapAction
        }
        return canToggle(item) ? .toggle : .openDetails
    }

    /// Whether an explicit on or off can be tried on `item`: a device with a power control always can
    /// (every path is tried, R3), whatever its reach says; the others by their own state.
    func canSetPower(_ item: HomeItem) -> Bool {
        if case .device(let row) = item { return deviceModel(row)?.powerControl != nil }
        return isOn(item) != nil
    }

    /// Whether anything in the room can be told to switch.
    func canSetPower(_ room: HomeRoom) -> Bool {
        room.devices.contains { canSetPower(.device($0)) } || canSwitch(room) || room.groups.contains { !$0.controllable.isEmpty }
    }

    /// How many Tuya devices of `items` have no live power value (counted as unknown, never as off).
    /// `withLight` counts a fan that is off while its own light has none, too.
    func unknownCount(_ items: [HomeItem], withLight: Bool = false) -> Int {
        items.filter { item in
            guard case .device(let row) = item, let model = deviceModel(row), model.powerControl != nil else { return false }
            return model.reach.power.countsAsUnknown || (withLight && model.isOn == false && model.ownLightIsUnknown)
        }.count
    }

    // MARK: - Hide from Home

    /// A quiet device (S5) the user hid, until the cloud hears from it again: its last report is
    /// newer than the hide, or it is no longer quiet. Hidden devices stay in rooms and Settings.
    func isHiddenFromHome(_ item: HomeItem) -> Bool {
        guard case .device(let row) = item, let hidden = hiddenFromHome.hiddenDate(row.id),
              let facts = deviceModel(row)?.reachFacts(), let state = reach(row)?.state, state == .goneQuiet
        else { return false }
        return (facts.cloudLastReport ?? .distantPast) <= hidden
    }

    /// Whether the page offers "Hide from Home": the device is quiet and not hidden yet.
    func canHideFromHome(_ row: DeviceRow) -> Bool {
        reach(row)?.state == .goneQuiet && !isHiddenFromHome(.device(row))
    }

    /// The favourites Home shows: the same list without the quiet devices the user hid.
    var homeFavoriteItems: [HomeItem] { favoriteItems.filter { !isHiddenFromHome($0) } }

    /// The same items with the quiet devices moved to the end, each part in its own order, so a
    /// room's live devices come first. A device that wakes goes back to its place by itself.
    func quietLast(_ items: [HomeItem]) -> [HomeItem] {
        items.filter { !isQuiet($0) } + items.filter { isQuiet($0) }
    }

    /// True for a device whose reach has gone quiet (S5); a room page dims its tile.
    func isQuiet(_ item: HomeItem) -> Bool {
        guard case .device(let row) = item else { return false }
        return reach(row)?.state == .goneQuiet
    }
}

extension ReachPresenter {
    /// The presenter for this iPhone or iPad: the reader's locale and calendar, and the device's own
    /// name ("iPhone", "iPad") for "nearby this iPhone".
    @MainActor static var onThisDevice: ReachPresenter {
        ReachPresenter(locale: .current, calendar: .current, here: UIDevice.current.model)
    }
}
