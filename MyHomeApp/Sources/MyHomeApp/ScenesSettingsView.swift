// baseline-guard:allow new source file, no prior baseline
// Settings → Scenes: add, rename and delete scenes, edit their trigger
// phrases, and add / remove / reorder steps. A step's action menu is built
// from the chosen device's own capabilities (DeviceController.sceneOptions),
// so the editor only offers what the device can do — including a speaker's
// real input list and a fan's real gears and modes.
import SwiftUI
import MyHomeCore

/// The action kinds the editor offers; maps to / from SceneAction.
private enum SceneActionKind: String, CaseIterable, Identifiable {
    case powerOn, powerOff, level, fanSpeed, mode, volume, mute, unmute, input
    case coverOpen, coverClose, coverStop
    /// A step saved on the iPhone or iPad that has no kind of its own here. Shown, never offered.
    case datapoint, kept
    var id: String { rawValue }

    init(_ action: SceneAction) {
        switch action {
        case .power(let on): self = on ? .powerOn : .powerOff
        case .level: self = .level
        case .fanSpeed: self = .fanSpeed
        case .mode: self = .mode
        case .volume: self = .volume
        case .mute(let muted): self = muted ? .mute : .unmute
        case .input: self = .input
        case .cover(let cover):
            switch cover {
            case .open: self = .coverOpen
            case .close: self = .coverClose
            case .stop: self = .coverStop
            }
        case .datapoint: self = .datapoint
        case .kept: self = .kept
        }
    }

    var title: String {
        switch self {
        case .powerOn: return "Turn on"
        case .powerOff: return "Turn off"
        case .level: return "Set level"
        case .fanSpeed: return "Fan speed"
        case .mode: return "Mode"
        case .volume: return "Volume"
        case .mute: return "Mute"
        case .unmute: return "Unmute"
        case .input: return "Input"
        case .coverOpen: return "Open"
        case .coverClose: return "Close"
        case .coverStop: return "Stop"
        case .datapoint: return "Set to"
        case .kept: return SceneAction.keptText
        }
    }

    /// nil for a kind the editor never offers.
    var capability: SemanticCapability? {
        switch self {
        case .powerOn, .powerOff: return .power
        case .level: return .level
        case .fanSpeed: return .fanSpeed
        case .mode: return .mode
        case .volume: return .volume
        case .mute, .unmute: return .mute
        case .input: return .input
        case .coverOpen, .coverClose, .coverStop: return .openClose
        case .datapoint, .kept: return nil
        }
    }

    /// The kind's starting action for a device, derived from its own ranges and lists; nil for a kind
    /// the editor never offers.
    func defaultAction(_ options: SceneActionOptions) -> SceneAction? {
        switch self {
        case .powerOn: return .power(true)
        case .powerOff: return .power(false)
        case .level: return .level((Percent.range.lowerBound + Percent.range.upperBound) / 2)
        case .fanSpeed: return .fanSpeed(options.fanSpeedRange?.lowerBound ?? 1)
        case .mode: return .mode(options.modes.first ?? "")
        case .volume: return .volume((options.volumeRange.lowerBound + options.volumeRange.upperBound) / 2)
        case .mute: return .mute(true)
        case .unmute: return .mute(false)
        case .input: return .input(options.inputs.first?.value ?? "")
        case .coverOpen: return .cover(.open)
        case .coverClose: return .cover(.close)
        case .coverStop: return .cover(.stop)
        case .datapoint, .kept: return nil
        }
    }
}

struct ScenesSettingsView: View {
    @ObservedObject private var scenes: SceneStore
    @ObservedObject private var store: DeviceStore
    @StateObject private var runModel = SceneRunModel()
    @ObservedObject private var registry = SceneRunRegistry.shared
    @ObservedObject private var clock = DayPhaseClock.shared
    @State private var selection: UUID?
    private let controller: DeviceController
    /// True in the dashboard window: adds the toolbar button and the File ▸ New Scene action.
    private let inWindow: Bool

    init(services: AppServices, inWindow: Bool = true) {
        self.inWindow = inWindow
        _scenes = ObservedObject(wrappedValue: services.scenes)
        _store = ObservedObject(wrappedValue: services.store)
        controller = services.controller
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(scenes.scenes) { scene in
                        Text(scene.shownTitle).tag(scene.id)
                    }
                }
                Divider()
                HStack {
                    Button { addScene() } label: { Image(systemName: "plus") }
                        .help("Add a scene")
                    Button { deleteSelected() } label: { Image(systemName: "minus") }
                        .help("Delete the selected scene")
                        .disabled(selection == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(8)
            }
            .frame(width: 170)
            .homeTintedColumn(inWindow ? clock.phase : nil)
            Divider()
            if let id = selection, scenes.scene(id: id) != nil {
                editor(for: id)
                    .homeTintedColumn(inWindow ? clock.phase : nil, editor: true)
            } else {
                Text(scenes.scenes.isEmpty ? "No scenes yet. Add one with +." : "Select a scene.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if selection == nil { selection = scenes.scenes.first?.id } }
        .toolbar {
            if inWindow {
                ToolbarItem {
                    Button { addScene() } label: { Label("New Scene", systemImage: "plus").labelStyle(.titleAndIcon) }
                        .buttonStyle(.borderedProminent)
                        .help("Create a new scene (⌘N)")
                }
            }
        }
        .focusedSceneValue(\.addSceneAction, inWindow ? { addScene() } : nil)
    }

    private func addScene() {
        selection = scenes.add(HomeScene(name: "")).id
    }

    private func deleteSelected() {
        guard let id = selection else { return }
        scenes.delete(id: id)
        selection = scenes.scenes.first?.id
    }

    private func binding(for id: UUID) -> Binding<HomeScene> {
        Binding(get: { scenes.scene(id: id) ?? HomeScene(id: id, name: "") }, set: { scenes.update($0) })
    }

    private func editor(for id: UUID) -> some View {
        let scene = binding(for: id)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Name", text: scene.name)
                    .settingsField()
                phrasesEditor(scene.phrases)
                Divider()
                Text("Steps").font(.headline)
                SettingsFootnote("Steps on the same device run in this order; different devices run together. A wait holds the steps after it back.")
                ForEach(scene.steps) { $step in
                    if step.isWait {
                        waitRow($step, scene: scene)
                    } else if !controller.canRun(step) {
                        keptRow(step, scene: scene)
                    } else {
                        stepRow($step, scene: scene)
                    }
                }
                HStack {
                    Button("Add step") { addStep(to: scene) }
                        .disabled(store.devices.isEmpty)
                    Button("Add wait") { addWait(to: scene) }
                    Spacer()
                    runControls(scene.wrappedValue, id: id)
                }
                if let result = runModel.result, runModel.runningId == nil {
                    SettingsResultMessage(result.allSent ? .info(result.detailText) : .warning(result.detailText))
                }
                Toggle("Ask before running", isOn: scene.asksFirst)
                SettingsFootnote("Clicking Run shows the action count first. Scheduled times run without asking.")
                Divider()
                SceneTriggersEditor(triggers: scene.triggers)
            }
            .padding(12)
        }
    }

    private func phrasesEditor(_ phrases: Binding<[String]>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsFootnote("Also run when I say")
            // Bounds-checked: a row can outlive its element for one render pass after a removal.
            ForEach(Array(phrases.wrappedValue.indices), id: \.self) { index in
                HStack {
                    TextField("Phrase", text: Binding(
                        get: { phrases.wrappedValue.indices.contains(index) ? phrases.wrappedValue[index] : "" },
                        set: { if phrases.wrappedValue.indices.contains(index) { phrases.wrappedValue[index] = $0 } }))
                        .settingsField()
                    Button { if phrases.wrappedValue.indices.contains(index) { phrases.wrappedValue.remove(at: index) } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
            }
            Button("Add phrase") { phrases.wrappedValue.append("") }
                .buttonStyle(.borderless)
        }
    }

    // MARK: Steps

    /// Devices plus one entry per Briturn group (its lights share the room's name).
    private var targets: [SceneTargetOption] { controller.sceneTargets() }

    private func addStep(to scene: Binding<HomeScene>) {
        let all = targets
        guard let target = all.first(where: { controller.sceneOptions(forTarget: $0.id)?.supports(.power) == true }) ?? all.first else { return }
        scene.wrappedValue.steps.append(SceneStep(deviceId: target.id, action: .power(true)))
    }

    private func addWait(to scene: Binding<HomeScene>) {
        scene.wrappedValue.steps.append(.wait(seconds: AppSettings.defaultSceneWaitSeconds))
    }

    /// Run, or "Waiting…" / "Running…" with a Stop button while the scene is going (also when voice or its schedule started it).
    @ViewBuilder
    private func runControls(_ scene: HomeScene, id: UUID) -> some View {
        if let wait = registry.waitState(id) {
            SceneWaitCountdown(wait: wait).foregroundStyle(.secondary)
        }
        SceneStopButton(sceneId: id, registry: registry)
        SceneRunButton(scene: scene, model: runModel, controller: controller, title: registry.isRunning(id) ? "Running…" : "Run")
        // One per scene: an open question never carries over to the next scene selected.
        .id(id)
        .disabled(runModel.isRunning || registry.isRunning(id) || scene.deviceSteps.isEmpty)
    }

    /// A "Wait N s" row: clock icon, the seconds (typed or stepped, held to the configured range), reorder, delete.
    private func waitRow(_ step: Binding<SceneStep>, scene: Binding<HomeScene>) -> some View {
        let seconds = Binding(get: { step.wrappedValue.waitSeconds ?? AppSettings.defaultSceneWaitSeconds },
                              set: { step.wrappedValue.waitSeconds = AppSettings.clampedSceneWait($0) })
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "clock")
            Text("Wait")
            TextField("Seconds", value: seconds, format: .number)
                .settingsField()
                .frame(width: 56)
            Stepper("Seconds", value: seconds, in: AppSettings.sceneWaitSecondsRange)
                .labelsHidden()
            Text("s")
            Spacer(minLength: 0)
            Button { move(step.wrappedValue.id, by: -1, in: scene) } label: { Image(systemName: "chevron.up") }
            Button { move(step.wrappedValue.id, by: 1, in: scene) } label: { Image(systemName: "chevron.down") }
            Button { scene.wrappedValue.steps.removeAll { $0.id == step.wrappedValue.id } } label: { Image(systemName: "trash") }
        }
        .buttonStyle(.borderless)
    }

    /// A step made on the iPhone or iPad that the Mac cannot run: named, movable and removable, not editable.
    private func keptRow(_ step: SceneStep, scene: Binding<HomeScene>) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(controller.sceneDeviceName(step.deviceId) ?? "Missing device")
            Text(SceneAction.keptText).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button { move(step.id, by: -1, in: scene) } label: { Image(systemName: "chevron.up") }
            Button { move(step.id, by: 1, in: scene) } label: { Image(systemName: "chevron.down") }
            Button { scene.wrappedValue.steps.removeAll { $0.id == step.id } } label: { Image(systemName: "trash") }
        }
        .buttonStyle(.borderless)
    }

    private func stepRow(_ step: Binding<SceneStep>, scene: Binding<HomeScene>) -> some View {
        // The step in the Mac's own words; it is only rewritten when the user changes it.
        let shown = Binding(get: { controller.shownAction(for: step.wrappedValue) }, set: { step.wrappedValue.action = $0 })
        let target = controller.sceneMenuTarget(step.wrappedValue.deviceId)
        let options = controller.sceneOptions(forTarget: step.wrappedValue.deviceId) ?? SceneActionOptions()
        let all = targets
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Picker("Device", selection: deviceBinding(step)) {
                if !all.contains(where: { $0.id == target }) {
                    Text("Missing device").tag(target)
                }
                ForEach(all) { target in Text(target.label).tag(target.id) }
            }
            .labelsHidden()
            .frame(width: 150)
            Picker("Action", selection: kindBinding(shown, options: options)) {
                ForEach(kinds(for: options, current: shown.wrappedValue)) { kind in Text(kind.title).tag(kind) }
            }
            .labelsHidden()
            .frame(width: 110)
            valueControl(shown, options: options)
            Spacer(minLength: 0)
            Button { move(step.wrappedValue.id, by: -1, in: scene) } label: { Image(systemName: "chevron.up") }
            Button { move(step.wrappedValue.id, by: 1, in: scene) } label: { Image(systemName: "chevron.down") }
            Button { scene.wrappedValue.steps.removeAll { $0.id == step.wrappedValue.id } } label: { Image(systemName: "trash") }
        }
        .buttonStyle(.borderless)
    }

    /// Kinds the device supports, plus the step's current one so a saved step never loses its menu entry.
    private func kinds(for options: SceneActionOptions, current: SceneAction) -> [SceneActionKind] {
        let supported = supportedKinds(options)
        let now = SceneActionKind(current)
        return supported.contains(now) ? supported : [now] + supported
    }

    private func supportedKinds(_ options: SceneActionOptions) -> [SceneActionKind] {
        SceneActionKind.allCases.filter { kind in
            guard let capability = kind.capability, options.supports(capability) else { return false }
            if kind == .mode { return !options.modes.isEmpty }
            if kind == .input { return !options.inputs.isEmpty }
            return true
        }
    }

    /// Changing the device keeps the action when the new device can do it, else resets to its first.
    private func deviceBinding(_ step: Binding<SceneStep>) -> Binding<String> {
        Binding(get: { controller.sceneMenuTarget(step.wrappedValue.deviceId) }, set: { newId in
            // Read before the device changes: a data point only has a wording on the device it was made for.
            var edited = step.wrappedValue
            edited.action = controller.shownAction(for: edited)
            edited.deviceId = newId
            if let options = controller.sceneOptions(forTarget: newId) {
                let supported = supportedKinds(options)
                if !supported.contains(SceneActionKind(edited.action)), let action = supported.first?.defaultAction(options) {
                    edited.action = action
                }
            }
            step.wrappedValue = edited
        })
    }

    private func kindBinding(_ action: Binding<SceneAction>, options: SceneActionOptions) -> Binding<SceneActionKind> {
        Binding(get: { SceneActionKind(action.wrappedValue) },
                set: { if let chosen = $0.defaultAction(options) { action.wrappedValue = chosen } })
    }

    @ViewBuilder
    private func valueControl(_ action: Binding<SceneAction>, options: SceneActionOptions) -> some View {
        switch action.wrappedValue {
        case .level(let value):
            Stepper("\(value)%", value: Binding(get: { value }, set: { action.wrappedValue = .level($0) }), in: Percent.range, step: 5)
        case .volume(let value):
            Stepper("\(value)%", value: Binding(get: { value }, set: { action.wrappedValue = .volume($0) }), in: options.volumeRange, step: 5)
        case .fanSpeed(let value):
            Stepper("\(value)", value: Binding(get: { value }, set: { action.wrappedValue = .fanSpeed($0) }),
                    in: options.fanSpeedRange ?? value...value)
        case .mode(let value):
            Picker("Mode", selection: Binding(get: { value }, set: { action.wrappedValue = .mode($0) })) {
                ForEach(options.modes.contains(value) ? options.modes : [value] + options.modes, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
        case .input(let value):
            Picker("Input", selection: Binding(get: { value }, set: { action.wrappedValue = .input($0) })) {
                if !options.inputs.contains(where: { $0.value == value }) { Text(value).tag(value) }
                ForEach(options.inputs, id: \.value) { Text($0.label).tag($0.value) }
            }
            .labelsHidden()
        case .datapoint(_, let value):
            Text(value.description)
        case .power, .mute, .cover, .kept:
            EmptyView()
        }
    }

    private func move(_ id: UUID, by offset: Int, in scene: Binding<HomeScene>) {
        var steps = scene.wrappedValue.steps
        guard let index = steps.firstIndex(where: { $0.id == id }), steps.indices.contains(index + offset) else { return }
        steps.swapAt(index, index + offset)
        scene.wrappedValue.steps = steps
    }
}
