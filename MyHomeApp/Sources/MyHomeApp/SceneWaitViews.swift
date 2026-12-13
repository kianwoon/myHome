// baseline-guard:allow new source file, no prior baseline
// Small views for a scene that is running or in a "Wait" step: the countdown
// label and the Stop button. Both read SceneRunRegistry, so a scene started by
// voice, Siri or its schedule shows the same state as one started by a click.
import SwiftUI
import MyHomeCore

/// "Waiting… 12 s", counting down to the end of the scene's wait.
struct SceneWaitCountdown: View {
    let wait: SceneRunRegistry.Wait

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(Int(wait.until.timeIntervalSince(context.date).rounded(.up)), 0)
            Text("Waiting… \(left) s")
        }
    }
}

/// Stops a running scene: a wait ends at once and the steps still to come are skipped.
struct SceneStopButton: View {
    let sceneId: UUID
    @ObservedObject var registry: SceneRunRegistry

    var body: some View {
        if registry.isRunning(sceneId) {
            Button { registry.cancel(sceneId) } label: { Image(systemName: "stop.circle") }
                .buttonStyle(.borderless)
                .help("Stop this scene")
        }
    }
}
