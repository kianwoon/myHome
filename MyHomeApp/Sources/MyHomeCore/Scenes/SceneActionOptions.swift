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

/// One entry in the editor's device menu: a device, or a whole Briturn group.
public struct SceneTargetOption: Identifiable, Equatable, Sendable {
    /// What the step stores (a device id or `SceneStep.groupTarget`).
    public let id: String
    public let label: String
}

extension DeviceController {
    /// Briturn lights sharing a group (each is named after its room, so six
    /// "study room" lights would read as six identical entries).
    func briturnMembers(ofGroup group: String) -> [Device] {
        let key = SceneStep.groupKey(group)
        return store.devices.filter { store.isBriturn($0) && $0.group.map(SceneStep.groupKey) == key }
    }

    /// The device menu's own id for a step's target: a shared scene names a light group in lower case.
    public func sceneMenuTarget(_ target: String) -> String {
        guard let group = SceneStep.groupName(of: target), let name = briturnMembers(ofGroup: group).first?.group else { return target }
        return SceneStep.groupTarget(name)
    }

    /// The device menu: one entry per Briturn group ("study room lights (6)"),
    /// lone devices by name; a grouped light keeps its own entry only when it
    /// has a name of its own. Sorted by label.
    public func sceneTargets() -> [SceneTargetOption] {
        var options: [SceneTargetOption] = []
        var groups: [String: Int] = [:]
        for device in store.devices {
            if store.isBriturn(device), let group = device.group, !group.isEmpty {
                groups[group, default: 0] += 1
                if device.name.caseInsensitiveCompare(group) == .orderedSame { continue }
            }
            options.append(SceneTargetOption(id: device.id, label: device.name))
        }
        for (group, count) in groups {
            options.append(SceneTargetOption(id: SceneStep.groupTarget(group), label: Self.groupLabel(group, count: count)))
        }
        return options.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    // allow-hardcode: UI copy for a group entry.
    static func groupLabel(_ group: String, count: Int) -> String { "\(group) lights (\(count))" }

    /// Editor options for a step target: a group offers what its first light can do.
    public func sceneOptions(forTarget target: String) -> SceneActionOptions? {
        if let group = SceneStep.groupName(of: target) {
            return briturnMembers(ofGroup: group).first.map(sceneOptions(for:))
        }
        return device(id: target).map(sceneOptions(for:))
    }

    /// Editor options for a device. Capabilities the scene model cannot
    /// carry (colour, media) are left out.
    public func sceneOptions(for device: Device) -> SceneActionOptions {
        let profile = self.profile(for: device)
        var options = SceneActionOptions()
        let carried: Set<SemanticCapability> = [.power, .level, .fanSpeed, .mode, .volume, .mute, .input, .openClose]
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
