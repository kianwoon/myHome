import SwiftUI

/// Edits one scene: its name and its steps (target, action, value), with
/// reordering, deletion and a Run button. Every change is saved at once.
struct SceneEditorView: View {
    let sceneID: UUID
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    @ObservedObject var context: HomeContext
    @State private var confirmRun = false

    private var options: SceneOptions { SceneOptions(context: context) }

    var body: some View {
        if let scene = scenes.scene(id: sceneID) {
            Form {
                GlowSection {
                    GlassTextField("scene.name.placeholder", text: Binding(
                        get: { scene.name }, set: { name in edit { $0.name = name } }))
                }
                GlowSection("scene.icon") {
                    SceneIconPicker(selection: scene.icon ?? GlowTheme.metrics.scene.defaultIcon) { symbol in
                        edit { $0.icon = symbol }
                    }
                }
                GlowSection("scene.steps") {
                    ForEach(scene.steps) { step in
                        SceneStepRow(step: step, options: options) { changed in
                            edit { scene in
                                if let index = scene.steps.firstIndex(where: { $0.id == changed.id }) { scene.steps[index] = changed }
                            }
                        }
                    }
                    .onMove { source, destination in edit { $0.steps.move(fromOffsets: source, toOffset: destination) } }
                    .onDelete { offsets in edit { $0.steps.remove(atOffsets: offsets) } }
                    HStack {
                        Button("scene.addStep", action: addStep).disabled(options.groups.isEmpty)
                        Spacer()
                        // Without the plist's scenes section there is no default or maximum, so no wait can be added.
                        if let settings = options.sceneSettings {
                            Button("scene.addWait") { edit { $0.steps.append(MobileSceneStep(waitSeconds: settings.defaultWaitSeconds)) } }
                        }
                    }
                    .buttonStyle(.borderless)
                }
                GlowSection {
                    Toggle("scene.asksFirst", isOn: Binding(
                        get: { scene.asksFirst }, set: { asks in edit { $0.asksFirst = asks } }))
                } footer: { Text("scene.asksFirst.note") }
                GlowSection {
                    HStack {
                        if runs.runningId == scene.id {
                            Button("scenes.stop", role: .destructive) { runs.stop() }
                            Spacer()
                            ProgressView()
                        } else {
                            Button("scenes.run") { if scene.asksFirst { confirmRun = true } else { runs.start(scene) } }
                                .disabled(runs.isRunning || scene.steps.isEmpty)
                                .sceneRunDialog(scene, runs: runs, isPresented: $confirmRun)
                        }
                    }
                    SceneWaitingText(runs: runs)
                    if let result = runs.result, runs.resultSceneId == scene.id { SceneResultText(result: result) }
                }
            }
            .glowForm()
            .glowTitle(Text(verbatim: scene.displayName))
            .toolbar { if !scene.steps.isEmpty { EditButton() } }
        }
    }

    /// Applies a change to the stored scene.
    private func edit(_ change: (inout MobileScene) -> Void) {
        guard var scene = scenes.scene(id: sceneID) else { return }
        change(&scene)
        scenes.update(scene)
    }

    /// Appends a step for the first target that offers anything, starting on its first choice.
    private func addStep() {
        guard let target = options.groups.first?.targets.first,
              let choice = options.choices(for: target).first else { return }
        let step = MobileSceneStep(targetKey: target.key, action: options.defaultAction(choice, target: target))
        edit { $0.steps.append(step) }
    }
}
