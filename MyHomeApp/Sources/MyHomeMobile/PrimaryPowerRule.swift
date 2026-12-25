import Foundation
import HomeReach

/// Which datapoint of a multi-control device means "power", chosen by the
/// plist's `home.primaryPowerRule`. The rule only uses spec facts (type, access
/// mode, dp id), never names.
enum PrimaryPowerRule: String, Decodable, Equatable, Sendable {
    /// Tuya's standard-instruction convention: the writable boolean dp with
    /// the lowest dp id is the main switch, except on a fan light, whose
    /// standard fan switch is (its lowest is the light).
    case lowestBooleanDp
    /// Only a device with exactly one boolean control is switchable.
    case none

    /// The power control among `controls` (already sorted by dp id, ascending).
    func pick(from controls: [BooleanControl]) -> BooleanControl? {
        switch self {
        case .lowestBooleanDp:
            return controls.first { $0.writable && LitTuyaCodes.fanPower.contains($0.code) } ?? controls.first { $0.writable }
        case .none: return controls.count == 1 ? controls[0] : nil
        }
    }
}
