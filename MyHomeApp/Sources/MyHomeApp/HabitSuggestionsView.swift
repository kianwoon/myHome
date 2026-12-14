// baseline-guard:allow new source file, no prior baseline
// Passive cards for routines the app noticed ("You often do this around 09:10
// on weekdays: …") with [Save as scene…] and [Dismiss]. Shown beside the scene
// buttons in the menu and the main window. Never a question and never spoken:
// ignoring a card costs nothing, and the click on Save is the household's yes.
import SwiftUI
import MyHomeCore

struct HabitSuggestionsView: View {
    let layout: SceneButtonsView.Layout
    @ObservedObject private var advisor: HabitAdvisor
    @ObservedObject private var assistant: AssistantCoordinator

    @MainActor
    init(layout: SceneButtonsView.Layout) {
        let services = AppServices.shared
        self.layout = layout
        _advisor = ObservedObject(wrappedValue: services.habits)
        _assistant = ObservedObject(wrappedValue: services.assistant)
    }

    var body: some View {
        if !advisor.suggestions.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(advisor.suggestions) { candidate in
                    HabitSuggestionCard(candidate: candidate, layout: layout, advisor: advisor, scenes: assistant.sceneAssistant)
                }
            }
            .padding(.horizontal, layout == .window ? 14 : 4)
            .padding(.vertical, layout == .window ? 8 : 0)
        }
    }
}

private struct HabitSuggestionCard: View {
    let candidate: HabitCandidate
    let layout: SceneButtonsView.Layout
    let advisor: HabitAdvisor
    let scenes: SceneAssistant
    @State private var naming = false
    @State private var newName = ""
    @State private var problem: String?
    /// Off by default: a saved routine only runs on its own when the household ticks this.
    @State private var runAutomatically = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(scenes.summary(for: candidate))
                .font(.caption)
                .wallpaperSubtext(on: layout == .window)
                .lineLimit(layout == .menu ? 4 : 6)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Button("Save as scene…") {
                    newName = scenes.suggestedName(for: candidate)
                    runAutomatically = false
                    problem = nil
                    naming.toggle()
                }
                // A popover inside the menu-bar panel can close the panel when focus moves: the menu shows the form inline.
                .popover(isPresented: layout == .window ? $naming : .constant(false), arrowEdge: .bottom) { namingForm.restoringSystemScheme() }
                Button("Dismiss") { advisor.dismiss(candidate) }
                    .buttonStyle(.borderless)
                    .help("Don't suggest this again")
                Spacer(minLength: 0)
            }
            if layout == .menu, naming { namingForm }
        }
    }

    private var namingForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Save as a scene").font(.headline)
            Text(scenes.summary(for: candidate)).font(.caption).foregroundStyle(.secondary).lineLimit(4)
            TextField("Scene name", text: $newName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            Toggle(candidate.runAutomaticallyText, isOn: $runAutomatically)
                .toggleStyle(.checkbox)
                .font(.caption)
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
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
        if let reason = scenes.saveSuggestion(candidate, named: newName, advisor: advisor, runAutomatically: runAutomatically) {
            problem = reason
            return
        }
        naming = false
        AppLog.assistant.info("habit suggestion saved as a scene")
    }
}
