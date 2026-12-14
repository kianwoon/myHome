import SwiftUI

extension HomeContext {
    /// "Closed", "Open" or "40% open" for a curtain with a reading; nil without one.
    func positionText(_ item: HomeItem, layout: HomeLayout) -> String? {
        guard let open = openPercent(item, layout: layout), let isOpen = isOpen(item, layout: layout) else { return nil }
        let percent = Int(open.rounded())
        if !isOpen { return String(localized: "tile.position.closed") }
        return percent >= 100 ? String(localized: "tile.position.open") : String(localized: "tile.position.percentOpen \(percent)")
    }

    /// The one short status a tile and its control card show for `item`.
    func stateText(_ item: HomeItem, layout: HomeLayout) -> String {
        switch item {
        case .device(let row):
            if !isReachable(row) { return String(localized: "tile.offline") }
            guard let model = deviceModel(row), model.powerControl != nil else {
                return positionText(item, layout: layout) ?? String(localized: "tile.controls")
            }
            guard let on = model.isOn else { return String(localized: "tile.unknown") }
            return on ? String(localized: "tile.on") : String(localized: "tile.off")
        case .lights(let group):
            // One short status, by priority: a light that cannot be reached ("Offline", "1 of 2 offline"),
            // else "Checking…" until a light reports, "Off", "1 of 2 on" while some are off, and a lit
            // light or group by its colour ("Warm white", "Ocean"). The full count is on the light's page.
            if let problem = group.tileProblem { return problem }
            guard group.knownCount > 0, let on = isOn(item) else { return String(localized: "tile.unknown") }
            if !on { return String(localized: "tile.off") }
            if group.rows.count > 1, group.onCount < group.rows.count { return HomeText.onOf(group.onCount, group.rows.count) }
            return lightColourName(item) ?? String(localized: "tile.on")
        case .speaker(let record):
            guard let on = speakers.isOn(record.id) else {
                return speakers.hasFailed(record.id) ? String(localized: "tile.offline") : String(localized: "tile.unknown")
            }
            return on ? String(localized: "tile.on") : String(localized: "speaker.standby")
        case .cast(let record):
            guard casts.isReachable(record.id) else {
                return casts.hasFailed(record.id) ? String(localized: "tile.offline") : String(localized: "tile.unknown")
            }
            return casts.state(record.id)?.appName ?? String(localized: "cast.ready")
        }
    }
}
