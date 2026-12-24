// baseline-guard:allow new source file, no prior baseline
// One-click scene buttons for the menu bar (the window's scene tiles are SceneStrip), plus the
// run model they share with the Settings editor's "Run" button. A run goes
// through SceneRunner (the same path as the spoken phrase and Siri) and the
// outcome text stays on screen until the next run.
import SwiftUI
import MyHomeCore

@MainActor
final class SceneRunModel: ObservableObject {
    /// The scene whose FIRST stage (up to its first wait) is still running from this view.
    @Published private(set) var runningId: UUID?
    @Published private(set) var result: SceneRunResult?
    /// Which run `result` belongs to, so a slow earlier run never overwrites a newer one's text.
    private var runToken = UUID()

    var isRunning: Bool { runningId != nil }

    /// Starts the scene through the shared registry. The first stage's outcome shows at once;
    /// a scene with a wait shows "Waiting…" with a Stop button, and its full outcome when it ends.
    func run(_ scene: HomeScene, controller: DeviceController) {
        guard runningId == nil else { return }
        runningId = scene.id
        result = nil
        let token = UUID()
        runToken = token
        Task {
            let started = await SceneRunRegistry.shared.start(scene, runner: SceneRunner(controller: controller), origin: .dashboard)
            // Nothing has run yet while the scene waits first (a "Wait" step, a speaker starting up): no outcome to show.
            if runToken == token { result = started.continues && started.first.outcomes.isEmpty ? nil : started.first }
            runningId = nil
            guard let rest = started.rest else { return }
            let whole = await rest.value
            if runToken == token { result = whole }
        }
    }
}

extension HomeScene {
    /// "Run Good night?": the question of a scene that asks first.
    var runQuestion: String { "Run \(displayName)?" }

    /// "5 actions": the count every scene card shows (a wait is not one).
    var actionsText: String { "\(deviceSteps.count) action\(deviceSteps.count == 1 ? "" : "s")" }
}

/// The scene "Run" button of the window's cards and the editor: runs at once, or after "Run X?" when
/// the scene asks first.
struct SceneRunButton: View {
    let scene: HomeScene
    let model: SceneRunModel
    let controller: DeviceController
    var title = "Run"
    @State private var confirming = false

    var body: some View {
        Button(title) { if scene.asksFirst { confirming = true } else { run() } }
            .confirmationDialog(scene.runQuestion, isPresented: $confirming) {
                Button("Run") { run() }.keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(scene.actionsText)
            }
    }

    private func run() { model.run(scene, controller: controller) }
}

struct SceneButtonsView: View {
    enum Layout { case menu, window }

    let layout: Layout
    private let controller: DeviceController
    @ObservedObject private var scenes: SceneStore
    @StateObject private var model = SceneRunModel()
    @ObservedObject private var registry = SceneRunRegistry.shared
    @ObservedObject private var assistant: AssistantCoordinator
    @ObservedObject private var scheduler: SceneScheduler
    /// The scene whose "Run X?" row stands in for the menu's buttons.
    @State private var confirmingId: UUID?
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

    /// The menu lists every scene; the window layout (Overview, under SceneStrip) shows only the
    /// passive "Save as scene…" offer and the record of the last scheduled run.
    private var hasContent: Bool {
        layout == .menu ? (!scenes.scenes.isEmpty || assistant.sceneOffer != nil)
                        : (assistant.sceneOffer != nil || scheduler.lastRun != nil)
    }

    var body: some View {
        if hasContent {
            VStack(alignment: .leading, spacing: 6) {
                offerRow
                if layout == .menu, let asking = confirmingId.flatMap(scenes.scene(id:)) {
                    confirmRow(asking)
                } else if layout == .menu {
                    HStack(spacing: 8) {
                        ForEach(scenes.scenes) { scene in
                            let noSteps = scene.deviceSteps.isEmpty
                            Button {
                                if scene.asksFirst { confirmingId = scene.id } else { model.run(scene, controller: controller) }
                            } label: {
                                HStack(spacing: 4) {
                                    if registry.isRunning(scene.id) { ProgressView().controlSize(.mini) }
                                    if let wait = registry.waitState(scene.id) {
                                        SceneWaitCountdown(wait: wait)
                                    } else {
                                        Text(title(scene))
                                    }
                                }
                            }
                            .disabled(model.isRunning || registry.isRunning(scene.id) || noSteps)
                            .help(noSteps ? "This scene has no steps yet." : "Run \(scene.displayName)")
                            SceneStopButton(sceneId: scene.id, registry: registry)
                        }
                        Spacer(minLength: 0)
                    }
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
            .onDisappear { confirmingId = nil }
        }
    }

    /// The question inline: a dialog inside the menu-bar panel can close the panel when focus moves.
    private func confirmRow(_ scene: HomeScene) -> some View {
        HStack(spacing: 8) {
            Text(scene.runQuestion)
            Text(scene.actionsText).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button("Cancel") { confirmingId = nil }.keyboardShortcut(.cancelAction)
            Button("Run") {
                confirmingId = nil
                model.run(scene, controller: controller)
            }
            .keyboardShortcut(.defaultAction)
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
