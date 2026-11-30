// baseline-guard:allow new source file, no prior baseline
// One-click scene buttons for the menu bar and the main window, plus the
// run model they share with the Settings editor's "Run" button. A run goes
// through SceneRunner (the same path as the spoken phrase and Siri) and the
// outcome text stays on screen until the next run.
import SwiftUI
import MyHomeCore

@MainActor
final class SceneRunModel: ObservableObject {
    @Published private(set) var runningId: UUID?
    @Published private(set) var result: SceneRunResult?

    var isRunning: Bool { runningId != nil }

    func run(_ scene: HomeScene, controller: DeviceController) {
        guard runningId == nil else { return }
        runningId = scene.id
        result = nil
        Task {
            let outcome = await SceneRunner(controller: controller).run(scene, origin: .dashboard)
            result = outcome
            runningId = nil
        }
    }
}

struct SceneButtonsView: View {
    enum Layout { case menu, window }

    let layout: Layout
    private let controller: DeviceController
    @ObservedObject private var scenes: SceneStore
    @StateObject private var model = SceneRunModel()

    @MainActor
    init(layout: Layout) {
        let services = AppServices.shared
        self.layout = layout
        controller = services.controller
        _scenes = ObservedObject(wrappedValue: services.scenes)
    }

    var body: some View {
        if !scenes.scenes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if layout == .window { Text("Scenes").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                    ForEach(scenes.scenes) { scene in
                        Button {
                            model.run(scene, controller: controller)
                        } label: {
                            HStack(spacing: 4) {
                                if model.runningId == scene.id { ProgressView().controlSize(.mini) }
                                Text(scene.displayName)
                            }
                        }
                        .disabled(model.isRunning || scene.steps.isEmpty)
                        .help(scene.steps.isEmpty ? "This scene has no steps yet." : "Run \(scene.displayName)")
                    }
                    Spacer(minLength: 0)
                }
                if let result = model.result {
                    Text(layout == .menu ? result.spokenText : result.detailText)
                        .font(.caption)
                        .foregroundStyle(result.allSent ? Color.secondary : Color.orange)
                        .lineLimit(layout == .menu ? 2 : 6)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, layout == .window ? 14 : 4)
            .padding(.vertical, layout == .window ? 8 : 0)
        }
    }
}
