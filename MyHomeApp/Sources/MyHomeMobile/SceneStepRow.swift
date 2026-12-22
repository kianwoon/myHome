import SwiftUI

/// One step in the editor: a target picker, an action picker over what that
/// target offers, and the value control for the chosen action. A target that
/// has vanished stays selectable as "Missing device", so the step can still be
/// retargeted or deleted.
struct SceneStepRow: View {
    let step: MobileSceneStep
    let options: SceneOptions
    let onChange: (MobileSceneStep) -> Void

    private var target: HomeTarget? { options.target(key: step.targetKey) }

    var body: some View {
        if case .wait(let seconds) = step.action {
            waitRow(seconds)
        } else {
            deviceRow
        }
    }

    /// A wait: a clock and a stepper over whole seconds, held between one and the configured maximum.
    @ViewBuilder
    private func waitRow(_ seconds: Int) -> some View {
        if let settings = options.sceneSettings {
            let held = settings.clampedWait(seconds)
            Stepper(value: Binding(get: { held }, set: { onChange(MobileSceneStep(id: step.id, waitSeconds: settings.clampedWait($0))) }),
                    in: 1...settings.maxWaitSeconds, step: settings.waitStepSeconds) {
                Label("scene.wait.seconds \(held)", systemImage: "clock")
            }
        } else {
            Label("scene.wait.seconds \(seconds)", systemImage: "clock").foregroundStyle(.glassSubtext)
        }
    }

    private var deviceRow: some View {
        VStack(alignment: .leading) {
            let groups = options.groups
            Picker("scene.step.target", selection: Binding(get: { step.targetKey }, set: retarget)) {
                // A saved key the picker does not list (gone, or nothing left to set) still needs a tag, or it shows blank.
                if !groups.contains(where: { $0.targets.contains { $0.key == step.targetKey } }) {
                    if let target = target { Text(target.name).tag(step.targetKey) } else {
                        Text("scene.missingDevice").tag(step.targetKey)
                    }
                }
                ForEach(groups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.targets, id: \.key) { Text($0.name).tag($0.key) }
                    }
                }
            }
            if let current = options.choice(of: step.action) {
                Picker("scene.step.action", selection: Binding(get: { current }, set: rechoose)) {
                    ForEach(shownChoices(including: current), id: \.self) {
                        Text(options.title(of: $0, target: target)).tag($0)
                    }
                }
                SceneValueControl(action: step.action, options: options, target: target) { changed in
                    onChange(MobileSceneStep(id: step.id, targetKey: step.targetKey, action: changed))
                }
            } else {
                Text("scene.action.unsupported").foregroundStyle(.glassSubtext)
            }
        }
    }

    /// What the target offers now, plus the saved choice when the target no longer offers it.
    private func shownChoices(including saved: SceneOptions.Choice) -> [SceneOptions.Choice] {
        let offered = options.choices(for: target)
        return offered.contains(saved) ? offered : offered + [saved]
    }

    /// A new target keeps a power action when it can switch, else starts on its first choice.
    private func retarget(_ key: String) {
        let next = options.target(key: key)
        let offered = options.choices(for: next)
        var action = step.action
        if case .power = step.action, offered.contains(.power) {
            // unchanged
        } else if let first = offered.first {
            action = options.defaultAction(first, target: next)
        }
        onChange(MobileSceneStep(id: step.id, targetKey: key, action: action))
    }

    private func rechoose(_ choice: SceneOptions.Choice) {
        onChange(MobileSceneStep(id: step.id, targetKey: step.targetKey,
                                 action: options.defaultAction(choice, target: target)))
    }
}
