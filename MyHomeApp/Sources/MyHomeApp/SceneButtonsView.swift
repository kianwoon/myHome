// baseline-guard:allow new source file, no prior baseline
// One-click scene buttons for the menu bar and the main window, plus the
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
            if runToken == token { result = started.first }
            runningId = nil
            guard let rest = started.rest else { return }
            let whole = await rest.value
            if runToken == token { result = whole }
        }
    }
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

    /// The window layout shows the title with its first letter capitalised ("working" -> "Working").
    private func displayTitle(_ scene: HomeScene) -> String {
        let text = title(scene)
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    /// The window layout's larger button: play glyph, title, and how many actions the scene runs.
    private func windowSceneButton(_ scene: HomeScene) -> some View {
        let noSteps = scene.deviceSteps.isEmpty
        let count = scene.deviceSteps.count
        if let theme = MacTheme.look { return AnyView(glassSceneTile(scene, theme: theme, count: count, noSteps: noSteps)) }
        return AnyView(Button {
            model.run(scene, controller: controller)
        } label: {
            HStack(spacing: 8) {
                if registry.isRunning(scene.id) {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "play.fill")
                }
                VStack(alignment: .leading, spacing: 1) {
                    if let wait = registry.waitState(scene.id) {
                        SceneWaitCountdown(wait: wait)
                    } else {
                        Text(displayTitle(scene)).font(.callout.weight(.semibold))
                    }
                    Text("\(count) action\(count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(model.isRunning || registry.isRunning(scene.id) || noSteps)
        .help(noSteps ? "This scene has no steps yet." : "Run \(scene.displayName)"))
    }

    /// The iPad board's scene tile: dark glass with the title, "n actions" and a white "Run" pill.
    private func glassSceneTile(_ scene: HomeScene, theme: MacGlowLook, count: Int, noSteps: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.tile.radius, style: .continuous)
        let blocked = model.isRunning || registry.isRunning(scene.id) || noSteps
        let card = theme.sceneCard
        return Button {
            model.run(scene, controller: controller)
        } label: {
            HStack(spacing: card.contentSpacing) {
                VStack(alignment: .leading, spacing: card.progressSpacing) {
                    if let wait = registry.waitState(scene.id) {
                        SceneWaitCountdown(wait: wait)
                    } else {
                        // One line, never broken mid-word: the tile is sized to fit the name.
                        Text(displayTitle(scene)).font(.system(size: card.nameSize, weight: .semibold))
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    }
                    Text("\(count) action\(count == 1 ? "" : "s")")
                        .font(.system(size: card.detailSize))
                        .foregroundStyle(Color.white.opacity(theme.glass.subtextOpacity))
                }
                Spacer(minLength: card.progressSpacing)
                if registry.isRunning(scene.id) {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Run")
                        .font(.system(size: card.capsuleTextSize, weight: .semibold))
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, card.capsulePadding)
                        .frame(height: card.capsuleHeight)
                        .background(Capsule().fill(Color.white.opacity(theme.tile.onFillOpacity)))
                }
            }
            .foregroundStyle(Color.white)
            .padding(card.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glowGlass(in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(blocked)
        .opacity(blocked && !registry.isRunning(scene.id) ? theme.glass.dimmedOpacity : 1)
        .help(noSteps ? "This scene has no steps yet." : "Run \(scene.displayName)")
    }

    var body: some View {
        if !scenes.scenes.isEmpty || assistant.sceneOffer != nil {
            VStack(alignment: .leading, spacing: 6) {
                offerRow
                if layout == .window {
                    Text("Scenes").font(.headline).wallpaperText()
                    // Scenes that no longer fit on one row wrap onto the next.
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 8, alignment: .leading)],
                              alignment: .leading, spacing: 8) {
                        ForEach(scenes.scenes) { scene in
                            HStack(spacing: 4) {
                                windowSceneButton(scene)
                                SceneStopButton(sceneId: scene.id, registry: registry)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        ForEach(scenes.scenes) { scene in
                            let noSteps = scene.deviceSteps.isEmpty
                            Button {
                                model.run(scene, controller: controller)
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
                    .popover(isPresented: layout == .window ? $naming : .constant(false), arrowEdge: .bottom) { namingForm(offer).restoringSystemScheme() }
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
