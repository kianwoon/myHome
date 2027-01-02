import Foundation
import KeepOn

/// "Keep on": what a switch-off may touch. Every bulk off (`setRoom`, Turn All Off, a scene or
/// voice target) selects through `offSelection`; `setOn` is the backstop for any single write.
extension HomeContext {
    /// Whether the user marked `item` Keep on.
    func isKeptOn(_ item: HomeItem) -> Bool { keepOn.contains(item.key) }

    /// Waits, before an off that has to follow them, for the marks made on the other devices; whoever took the request
    /// started that read (`HomeSyncEngine.requestArrived`). False when the caller was stopped or iOS's time ran out
    /// meanwhile: the off must then not be sent, or it would go out when the app is opened again.
    func latestKeepOn() async -> Bool {
        await BackgroundTime.finishing {
            await self.sync?.latestForRequest()
            return !Task.isCancelled
        }
    }

    /// Whether the item can be marked: it has a power switch to turn off.
    func canKeepOn(_ item: HomeItem) -> Bool {
        switch item {
        case .device(let row): return deviceModel(row)?.powerControl != nil
        case .lights(let group): return !group.controllable.isEmpty
        case .speaker: return true
        case .cast: return false
        }
    }

    /// Splits `items` for a switch-off. `kept` holds only the Keep-on items that are on, the ones
    /// that really stay on; a Keep-on item that is off is neither switched nor reported.
    func offSelection(_ items: [HomeItem]) -> KeepOnSelection<HomeItem> {
        let selection = KeepOn.select(items, key: { $0.key }, keepOn: keepOn.keys)
        return KeepOnSelection(toSwitch: selection.toSwitch, kept: selection.kept.filter { isOn($0) == true })
    }

    /// "Internet and Main computer": the names of the items that stay on when `items` are switched off.
    func keptNames(_ items: [HomeItem]) -> [String] { offSelection(items).kept.map(\.title) }

    /// The room's off/on direction: there is something to turn off that is not Keep on. A room whose
    /// only lit items are Keep on offers "Turn Room On", never an off that does nothing.
    func offersOff(_ room: HomeRoom) -> Bool {
        counts(room.items.filter { !isKeptOn($0) }).on > 0
    }

    /// The dialog line naming what stays on, nil when nothing does.
    func stayingOnText(_ items: [HomeItem]) -> String? {
        let names = keptNames(items)
        guard !names.isEmpty else { return nil }
        return String(localized: "keepOn.staysOn \(ListFormatter.localizedString(byJoining: names))")
    }
}
