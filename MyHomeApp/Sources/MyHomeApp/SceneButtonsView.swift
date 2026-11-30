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
    @ObservedObject private var assistant: AssistantCoordinator
    @ObservedObject private var scheduler: SceneScheduler
    @State private var naming = false
    @State private var newName = ""
    @State private var namingProblem: String?

    @MainActor
    init(layout: Layout) {
        let services = AppServices.shared
        self.layout = layout
        controller = services.controller
        _scenes = ObservedObject(wrappedValue: services.scenes)
        _assistant = ObservedObject(wrappedValue: services.assistant)
        _scheduler = ObservedObject(wrappedValue: services.scheduler)
    }

    /// "Good night · 11:30 PM" when the scene has a time of its own.
    private func title(_ scene: HomeScene) -> String {
        guard let next = scene.nextRunText(after: Date(), calendar: .autoupdatingCurrent) else { return scene.displayName }
        return "\(scene.displayName) · \(next)"
    }

    var body: some View {
        if !scenes.scenes.isEmpty || assistant.sceneOffer != nil {
            VStack(alignment: .leading, spacing: 6) {
                offerRow
                HStack(spacing: 8) {
                    if layout == .window { Text("Scenes").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                    ForEach(scenes.scenes) { scene in
                        Button {
                            model.run(scene, controller: controller)
                        } label: {
                            HStack(spacing: 4) {
                                if model.runningId == scene.id { ProgressView().controlSize(.mini) }
                                Text(title(scene))
                            }
                        }
                        .disabled(model.isRunning || scene.steps.isEmpty)
                        .help(scene.steps.isEmpty ? "This scene has no steps yet." : "Run \(scene.displayName)")
                    }
                    Spacer(minLength: 0)
                }
                // A scheduled run is silent: this line is its record ("Good night ran at 11:30 PM — all done").
                if let run = scheduler.lastRun {
                    Text(run.text(calendar: .autoupdatingCurrent))
                        .font(.caption)
                        .foregroundStyle(run.result.allSent ? Color.secondary : Color.orange)
                        .lineLimit(layout == .menu ? 2 : 3)
                        .textSelection(.enabled)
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

    /// The passive "Save as scene…" offer for what was just done. Not a question: ignoring it costs nothing.
    @ViewBuilder
    private var offerRow: some View {
        if let offer = assistant.sceneOffer {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Button("Save as scene…") {
                        newName = ""
                        namingProblem = nil
                        naming.toggle()
                    }
                    .help(offer.summary)
                    // A popover inside the menu-bar panel can close the panel when focus moves: the menu shows the form inline.
                    .popover(isPresented: layout == .window ? $naming : .constant(false), arrowEdge: .bottom) { namingForm(offer) }
                    Button { assistant.sceneAssistant.dismissOffer() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Dismiss")
                    Spacer(minLength: 0)
                }
                if layout == .menu, naming { namingForm(offer) }
            }
        }
    }

    private func namingForm(_ offer: SceneOffer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Save as a scene").font(.headline)
            Text(offer.summary).font(.caption).foregroundStyle(.secondary).lineLimit(4)
            TextField("Scene name", text: $newName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            if let namingProblem {
                Text(namingProblem).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { naming = false }
                // A click in the app is the household's own yes: no spoken confirmation.
                Button("Save", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
        .frame(width: 280)
    }

    private func save() {
        if let problem = assistant.sceneAssistant.saveOffer(named: newName) {
            namingProblem = problem
        } else {
            naming = false
        }
    }
}
