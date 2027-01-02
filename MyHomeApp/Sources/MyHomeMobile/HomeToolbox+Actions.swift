import BriturnCloud
import Foundation
import HomeReach
import TuyaCloud

/// The writes behind `set_control` and `set_light`, addressed by an already
/// resolved model or group instead of a spoken name. The agent's name-based
/// tools and the scene runner both end here, so a write behaves the same
/// whoever asked for it.
extension HomeToolbox {
    /// How one datapoint write ended.
    enum DatapointOutcome: Equatable {
        /// The model was already writing another datapoint; nothing was sent.
        case busy
        /// The device (or cloud) read back the value that was sent.
        case confirmed
        /// Sent, but not confirmed; `code` is the model's error code, if it set one.
        case unconfirmed(code: String?)
        /// Nothing reached the device on any path.
        case noResponse
        /// Switching the device's power off was refused: the user set it to Keep on. Nothing was sent.
        case keptOn
        /// Stopped while it waited for the latest Keep on list; nothing was sent.
        case stopped
    }

    /// Writes `value` to `dpId` and reports what the read-back showed. A power-off of a Keep-on
    /// device is refused here too, so a datapoint write cannot get around the power gate.
    func writeDatapoint(_ model: DeviceModel, dpId: String, value: TuyaJSON) async -> DatapointOutcome {
        if dpId == model.powerControl?.dpId, value.boolValue == false {
            guard await context.latestKeepOn() else { return .stopped }
            if context.isKeptOn(.device(model.row)) { return .keptOn }
        }
        guard !model.blocksPower else { return .busy }
        switch await model.set(dpId: dpId, value: value) {
        case .done?: return .confirmed
        case .didNotRespond?: return .noResponse
        case .sentNotConfirmed?, nil: return .unconfirmed(code: model.errorCode)
        }
    }

    /// What a light change did across the groups it was sent to.
    struct LightOutcome: Equatable {
        /// Groups whose lights took the change.
        let applied: Int
        /// Groups that have a light able to take it.
        let supported: Int
        /// Briturn's error code after the last send, if any.
        let errorCode: String?
    }

    /// Sends `request` to each group in turn (Briturn keeps only the newest
    /// queued change, so groups never overlap). Nil when it was stopped while it waited for the latest Keep on list.
    func applyLight(_ request: LightRequest, to groups: [BriturnGroup]) async -> LightOutcome? {
        let briturn = context.briturn
        if request.brightness == 0 { guard await context.latestKeepOn() else { return nil } }
        var applied = 0, supported = 0
        for stale in groups {
            let group = briturn.groups.first { $0.id == stale.id } ?? stale
            guard let change = request.adjustment(currentBrightness: group.representativeState?.brightnessPercent),
                  !group.controllable.isEmpty, group.controllable.contains(where: { change.isSupported(by: $0) }) else { continue }
            supported += 1
            // Brightness 0 can switch a light off; a Keep-on group is left as it is.
            if request.brightness == 0, context.isKeptOn(.lights(group)) { continue }
            // Behind another command the change waits its turn and reports its own outcome.
            if await briturn.adjust(group, change) { applied += 1 }
        }
        return LightOutcome(applied: applied, supported: supported, errorCode: briturn.errorCode)
    }
}
