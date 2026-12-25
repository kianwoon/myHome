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
            // The status words come from the shared reach model (HomeReach): a live value, "Was on · ...",
            // Unknown, Checking, No response or Quiet. A device with no power switch shows its position
            // or "Controls" only while something live can read it.
            let reachText = reachTileStatus(row)
            guard let model = deviceModel(row), model.powerControl != nil else {
                guard hasLiveReading(row) else { return reachText ?? String(localized: "tile.controls") }
                return positionText(item, layout: layout) ?? String(localized: "tile.controls")
            }
            // A fan whose own light is on (a live value) says so.
            if model.lightIsOn == true {
                return model.isOn == true ? String(localized: "tile.onLightOn") : String(localized: "tile.lightOn")
            }
            return reachText ?? String(localized: "tile.unknown")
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
