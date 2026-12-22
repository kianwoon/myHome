// baseline-guard:allow new source file, no prior baseline
// Turns executed (or proposed) device commands into scene steps. One shared
// converter for every producer: the housekeeper's create_scene, "save that as
// X", the "Save as scene…" button and (later) learned habits all hand over
// `(target id, DeviceCommand)` pairs. A command a scene cannot carry (colour,
// media) or a device that is gone is NOT dropped silently: it is listed in
// `unsupported` and in the preview as "not saved: …". When the pairs name
// every light of a Briturn group with the same action, the group target is
// stored instead of the individual lights.
import Foundation

/// One entry of a scene being built: a command for a device (or group target), or a timed wait.
public enum SceneDraftItem {
    case device(String, DeviceCommand)
    case wait(Int)
    /// A step the Mac only keeps for the user's other devices: it goes back in place, untouched.
    case kept(SceneStep)
}

public struct SceneDraft: Equatable, Sendable {
    public var name: String
    public var steps: [SceneStep]
    /// What could not be saved, in words ("Desk lamp colour").
    public var unsupported: [String]
    /// One line for the confirmation question: "Study: Study Fan on, LS speaker on → input AUX (not saved: …)".
    public var preview: String

    /// False when the draft is empty or only waits: nothing to save as a scene.
    public var hasDeviceSteps: Bool { steps.contains { !$0.isWait } }

    public init(name: String, steps: [SceneStep], unsupported: [String], preview: String) {
        self.name = name
        self.steps = steps
        self.unsupported = unsupported
        self.preview = preview
    }

    @MainActor
    public static func make(name: String, actions: [(String, DeviceCommand)], controller: DeviceController) -> SceneDraft {
        make(name: name, items: actions.map { .device($0.0, $0.1) }, controller: controller)
    }

    /// Like `make(name:actions:)`, with timed waits between the commands. A
    /// wait ends a stage: lights of a group are only collapsed, and repeats
    /// only dropped, within one stage.
    @MainActor
    public static func make(name: String, items: [SceneDraftItem], controller: DeviceController) -> SceneDraft {
        var unsupported: [String] = []
        var steps: [SceneStep] = []
        var singles: [(id: String, action: SceneAction)] = []
        for item in items {
            switch item {
            case .wait(let seconds):
                steps += collapse(singles, controller: controller)
                singles = []
                steps.append(.wait(seconds: seconds))
            case .kept(let step):
                steps += collapse(singles, controller: controller)
                singles = []
                steps.append(step)
            case .device(let target, let command):
                guard controller.sceneOptions(forTarget: target) != nil else {
                    unsupported.append(unknownTargetText(target, controller: controller))
                    continue
                }
                guard let action = SceneAction(command) else {
                    let label = controller.sceneDeviceName(target) ?? target
                    unsupported.append(CommandPhrasing.action(command, target: label))
                    continue
                }
                if !singles.contains(where: { $0.id == target && $0.action == action }) { singles.append((target, action)) }
            }
        }
        steps += collapse(singles, controller: controller)
        let preview = previewText(name: name, steps: steps, unsupported: unsupported, controller: controller)
        return SceneDraft(name: name, steps: steps, unsupported: unsupported, preview: preview)
    }

    /// Every device of a Briturn group carrying the same action becomes one
    /// group step, placed where the group's first member appeared.
    @MainActor
    private static func collapse(_ singles: [(id: String, action: SceneAction)], controller: DeviceController) -> [SceneStep] {
        var covered: [String: Set<String>] = [:]   // "group|action" → member ids present
        func key(_ group: String, _ action: SceneAction) -> String { "\(group)|\(action)" }
        func group(of id: String) -> String? {
            guard let device = controller.device(id: id), controller.store.isBriturn(device),
                  let group = device.group, !group.isEmpty else { return nil }
            return group
        }
        for single in singles {
            if let group = group(of: single.id) { covered[key(group, single.action), default: []].insert(single.id) }
        }
        var steps: [SceneStep] = []
        var emitted = Set<String>()
        for single in singles {
            guard let group = group(of: single.id) else {
                steps.append(SceneStep(deviceId: single.id, action: single.action))
                continue
            }
            let groupKey = key(group, single.action)
            let members = controller.briturnMembers(ofGroup: group)
            let whole = Set(members.map(\.id)).isSubset(of: covered[groupKey] ?? [])
            // A lone light is just a device, unless it is named like its group (the editor then lists only the group).
            let worthGrouping = members.count > 1 || members.first?.name.caseInsensitiveCompare(group) == .orderedSame
            if whole, worthGrouping {
                if emitted.insert(groupKey).inserted { steps.append(SceneStep(deviceId: SceneStep.groupTarget(group), action: single.action)) }
            } else {
                steps.append(SceneStep(deviceId: single.id, action: single.action))
            }
        }
        return steps
    }

    @MainActor
    private static func unknownTargetText(_ target: String, controller: DeviceController) -> String {
        // allow-hardcode: spoken UI copy.
        SceneStep.groupName(of: target).map { "\($0) lights (none found)" } ?? "an unknown device"
    }

    // MARK: Wording

    /// "Study Fan on, LS speaker on → input AUX": one entry per device (first-seen order), its steps joined by →.
    @MainActor
    public static func stepsText(_ steps: [SceneStep], controller: DeviceController) -> String {
        var pieces: [String] = []
        var segment: [SceneStep] = []
        for step in steps {
            if let seconds = step.waitSeconds {
                if !segment.isEmpty { pieces.append(devicesText(segment, controller: controller)) }
                segment = []
                pieces.append(SceneStep.waitText(seconds))
            } else {
                segment.append(step)
            }
        }
        if !segment.isEmpty { pieces.append(devicesText(segment, controller: controller)) }
        // allow-hardcode: spoken UI copy.
        return pieces.joined(separator: ", then ")
    }

    /// One stage's device steps: "Study Fan on, LS speaker on → input AUX".
    @MainActor
    private static func devicesText(_ steps: [SceneStep], controller: DeviceController) -> String {
        var order: [String] = []
        var byDevice: [String: [String]] = [:]
        for step in steps {
            if byDevice[step.deviceId] == nil { order.append(step.deviceId) }
            byDevice[step.deviceId, default: []].append(phrase(controller.shownAction(for: step)))
        }
        return order.map { id in
            // allow-hardcode: spoken UI copy for a step whose device is gone.
            let name = controller.sceneDeviceName(id) ?? "a missing device"
            return "\(name) \((byDevice[id] ?? []).joined(separator: " → "))"
        }.joined(separator: ", ")
    }

    @MainActor
    static func previewText(name: String, steps: [SceneStep], unsupported: [String], controller: DeviceController) -> String {
        var text = "\(name): \(stepsText(steps, controller: controller))"
        // allow-hardcode: spoken UI copy.
        if !unsupported.isEmpty { text += " (not saved: \(unsupported.joined(separator: ", ")))" }
        return text
    }

    /// Short step wording: "on", "off", "open", "level 50%", "input AUX".
    static func phrase(_ action: SceneAction) -> String {
        switch action {
        case .power(let on): return on ? "on" : "off"
        default: return action.summary
        }
    }
}
