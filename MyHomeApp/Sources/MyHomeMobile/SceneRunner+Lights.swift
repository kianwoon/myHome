import BriturnCloud
import Foundation
import HomeReach

/// A step that went out. `status` is how it looked right after the send; a light's own answer comes later.
struct SceneSentStep {
    let index: Int
    let step: MobileSceneStep
    let target: HomeTarget?
    let status: SceneStepStatus
    /// When the step began, so only its own commands are waited for.
    let started: Date
}

/// Waiting for the lights' own answers: a command sent over Bluetooth shows its value before the light took it.
extension SceneRunner {
    /// Light steps go out one right after another; their answers are collected later.
    func answersLater(_ target: HomeTarget?) -> Bool {
        if case .item(.lights)? = target { return true }
        return false
    }

    /// Whether the lights in `sent` must have answered before `step` goes out: a wait and a room step come after
    /// everything before them, and a later step on the same lights after the earlier one.
    func needsAnswers(of sent: [SceneSentStep], before step: MobileSceneStep, on target: HomeTarget?) -> Bool {
        if case .wait = step.action { return true }
        if case .room? = target { return true }
        return sent.contains { $0.step.targetKey == step.targetKey }
    }

    /// How a step that went out ended, and which of its items stayed silent.
    func settled(_ sent: SceneSentStep, toolbox: HomeToolbox) async -> (status: SceneStepStatus, silent: [SceneSilentItem]) {
        var status = sent.status
        // The cloud can take a write for a device it has not yet noticed is gone: ask it again before judging.
        if status == .unconfirmed, hasUnconfirmedDevice(sent.target) { await context.refresh() }
        switch sent.target {
        case .item(let item)?:
            return await settled(item, after: status, action: sent.step.action, since: sent.started)
        case .room(let room)?:
            var silent = [SceneSilentItem]()
            for case .lights(let group) in room.items {
                let late = await silentLights(group, since: sent.started)
                if let late { silent.append(late) }
            }
            // The lights that did not answer have no reading by now, so the room is judged again.
            if !silent.isEmpty, case .power(let on) = sent.step.action {
                status = self.status(toolbox.roomOutcome(room, on: on, kept: status.keptNames), target: .room(room))
            }
            let known = Set(silent.map(\.key))
            silent += silentItems(sent.target, after: status, action: sent.step.action).filter { !known.contains($0.key) }
            return (status, silent)
        case nil:
            return (status, [])
        }
    }

    /// The same for one item, also when it is sent to again.
    func settled(_ item: HomeItem, after status: SceneStepStatus, action: MobileSceneAction,
                 since started: Date) async -> (status: SceneStepStatus, silent: [SceneSilentItem]) {
        guard case .lights(let group) = item, let late = await silentLights(group, since: started) else {
            return (status, silentItems(.item(item), after: status, action: action))
        }
        // Lights that were off the network from the start are waited for as well.
        var silent = late
        for other in silentItems(.item(item), after: status, action: action) { silent.lights.formUnion(other.lights) }
        silent.restAnswered = silent.lights.count < group.rows.count
        return (.failed(.noResponse), [silent])
    }

    /// `silent`, with the lights an earlier step on the same group still waits for: once such a light is back it
    /// gets every step it is owed in the listed order, so an earlier step never undoes a later one.
    func joining(_ silent: [SceneSilentItem], lightsHeldBy held: [SceneHeldStep], for sent: SceneSentStep,
                 after status: SceneStepStatus) -> [SceneSilentItem] {
        // Only silence is asked again: a step the group cannot do is not repeated.
        guard case .item(let item)? = sent.target, case .lights = item,
              status.wasSent || status == .failed(.noResponse) else { return silent }
        let owed = held.flatMap(\.waiting).filter { $0.key == item.key }.reduce(into: Set<String>()) { $0.formUnion($1.lights) }
        guard !owed.isEmpty else { return silent }
        var joined = silent.first ?? SceneSilentItem(item: item, restAnswered: true)
        joined.lights.formUnion(owed)
        return [joined]
    }

    /// The lights of `group` that did not take the command sent since `started`; nil when all did.
    private func silentLights(_ group: BriturnGroup, since started: Date) async -> SceneSilentItem? {
        let ids = group.rows.map(\.id)
        let failed = await context.briturn.deliveries.unanswered(ids, since: started)
        guard !failed.isEmpty else { return nil }
        return SceneSilentItem(item: .lights(group), lights: failed, restAnswered: failed.count < ids.count, sentTo: true)
    }
}
