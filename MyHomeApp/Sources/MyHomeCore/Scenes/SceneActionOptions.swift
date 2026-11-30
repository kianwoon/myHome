// baseline-guard:allow new source file, no prior baseline
// What the scene editor may offer for one device: only actions the device's
// own capabilities support, with its real mode names, fan gears, volume
// ceiling and (speakers) input list. Read from the same profile
// CapabilityMap plans against, so an offered action is one that can run.
import Foundation

public struct SceneInputOption: Equatable, Hashable, Sendable {
    /// Stored in the scene (the speaker's wire value).
    public let value: String
    /// Shown in the editor.
    public let label: String
}

public struct SceneActionOptions: Equatable, Sendable {
    public var capabilities: Set<SemanticCapability> = []
    public var modes: [String] = []
    /// Gear range for fanSpeed; nil when the device has no fan speed.
    public var fanSpeedRange: ClosedRange<Int>?
    public var volumeRange: ClosedRange<Int> = Percent.range
    public var inputs: [SceneInputOption] = []

    public init() {}

    public func supports(_ capability: SemanticCapability) -> Bool {
        capabilities.contains(capability)
    }
}

extension DeviceController {
    /// Editor options for a device. Capabilities the scene model cannot
    /// carry (colour, cover, media) are left out.
    public func sceneOptions(for device: Device) -> SceneActionOptions {
        let profile = self.profile(for: device)
        var options = SceneActionOptions()
        let carried: Set<SemanticCapability> = [.power, .level, .fanSpeed, .mode, .volume, .mute, .input]
        options.capabilities = CapabilityMap.supported(for: profile).intersection(carried)
        if options.supports(.mode) {
            options.modes = Array(Set(CapabilityMap.enumCapabilities(profile).flatMap(\.range))).sorted()
        }
        if options.supports(.fanSpeed), let target = CapabilityMap.fanSpeedTarget(profile) {
            options.fanSpeedRange = Int(target.range.lowerBound)...Int(target.range.upperBound)
        } else {
            options.capabilities.remove(.fanSpeed)
        }
        if options.supports(.volume), let ceiling = profile.kef?.maxVolume {
            options.volumeRange = Percent.range.lowerBound...min(ceiling, Percent.range.upperBound)
        }
        if options.supports(.input) {
            options.inputs = KEFInput.selectable.map { SceneInputOption(value: $0.wireValue, label: $0.label) }
        }
        return options
    }
}
