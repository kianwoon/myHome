import BriturnCloud
import Foundation
import SwiftUI

extension BriturnLightPage {
    /// The group or light the page controls, read fresh from the model.
    struct Subject {
        let title: String
        /// The full status of a group of several lights ("0 of 2 on, 1 offline"); nil for one light.
        let detail: String?
        /// The lights that cannot be reached, for the page's "Offline" note.
        let unreachable: [BriturnRow]
        let supportsBrightness: Bool
        let supportsWhite: Bool
        let supportsColour: Bool
        /// Whether any targeted light is online and lit.
        let isLit: Bool
        let isOn: Bool
        let canPower: Bool
        let state: BriturnState?
        let power: (Bool) async -> Void
        /// Returns whether the change was accepted.
        let send: (BriturnAdjustment) async -> Bool

        /// The colour the lit light(s) really show; nil when off or when no colour is reported.
        var lightColour: Color? {
            guard isOn, let state, let ends = LightTint.endpoints else { return nil }
            return state.displayColour(warm: ends.warm, cool: ends.cool).map(LightTint.color)
        }
    }

    var subject: Subject? {
        switch target {
        case .group(let id):
            guard let group = model.groups.first(where: { $0.id == id }) else { return nil }
            return Subject(title: group.displayTitle, detail: group.rows.count > 1 ? group.summary : nil,
                           unreachable: group.offlineRows, supportsBrightness: group.supportsBrightness,
                           supportsWhite: group.supportsWhite, supportsColour: group.supportsColour,
                           isLit: group.isOn, isOn: group.isOn, canPower: !group.controllable.isEmpty,
                           state: group.representativeState,
                           power: { [model] in await model.set(group, to: $0) },
                           send: { [model] change in
                               // A level alone goes to the lit members only; with the whole
                               // group off it goes to all, as colour and white do.
                               let now = model.groups.first { $0.id == group.id } ?? group
                               let lit = now.controllable.filter { $0.supportsBrightness && $0.isOn == true }.map(\.id)
                               if case .brightness(let percent) = change, !lit.isEmpty {
                                   return await model.setLitBrightness(ids: lit, percent: percent) == 0
                               }
                               return await model.adjust(group, change)
                           })
        case .row(let id):
            guard let row = model.namedRow(id: id) else { return nil }
            return Subject(title: row.displayName, detail: nil, unreachable: row.isUnreachable ? [row] : [],
                           supportsBrightness: row.supportsBrightness,
                           supportsWhite: row.supportsWhite, supportsColour: row.supportsColour,
                           isLit: row.isControllable && row.isOn == true, isOn: row.isOn == true,
                           canPower: row.canSwitch && row.isOn != nil, state: row.state,
                           power: { [model] in await model.set(row, to: $0) },
                           send: { [model] in await model.adjust(row, $0) })
        }
    }
}
