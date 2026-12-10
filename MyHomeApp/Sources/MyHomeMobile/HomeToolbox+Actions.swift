import BriturnCloud
import Foundation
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
    }

    /// Writes `value` to `dpId` and reports what the read-back showed.
    func writeDatapoint(_ model: DeviceModel, dpId: String, value: TuyaJSON) async -> DatapointOutcome {
        guard model.busyDp == nil else { return .busy }
        await model.set(dpId: dpId, value: value)
        if model.errorCode == nil, model.dpValues[dpId]?.sameValue(as: value) == true { return .confirmed }
        return .unconfirmed(code: model.errorCode)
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
    /// queued change, so groups never overlap).
    func applyLight(_ request: LightRequest, to groups: [BriturnGroup]) async -> LightOutcome {
        let briturn = context.briturn
        var applied = 0, supported = 0
        for stale in groups {
            let group = briturn.groups.first { $0.id == stale.id } ?? stale
            guard let change = request.adjustment(currentBrightness: group.representativeState?.brightnessPercent),
                  !group.controllable.isEmpty, group.controllable.contains(where: { change.isSupported(by: $0) }) else { continue }
            supported += 1
            guard briturn.busyID == nil else { continue }
            if await briturn.adjust(group, change) { applied += 1 }
        }
        return LightOutcome(applied: applied, supported: supported, errorCode: briturn.errorCode)
    }
}
