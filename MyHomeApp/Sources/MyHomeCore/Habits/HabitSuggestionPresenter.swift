// baseline-guard:allow new source file, no prior baseline
// Turns a mined HabitCandidate into what the household sees and what a save
// needs: the card sentence, a suggested scene name, and the scene draft built
// from the candidate's steps (group targets kept, unsupported steps listed).
// Shared by the passive suggestion card and the housekeeper's list/save tools.
import Foundation

extension HabitDayPattern {
    // allow-hardcode: UI copy.
    var phrase: String {
        switch self {
        case .weekdays: return "on weekdays"
        case .weekends: return "on weekends"
        case .daily: return "every day"
        }
    }
}

extension HabitTime {
    /// "09:10".
    var clockText: String { String(format: "%02d:%02d", hour, minute) }

    // allow-hardcode: UI copy; day-part boundaries are wording, not behaviour.
    var dayPart: String {
        switch hour {
        case 5..<12: return "Morning"
        case 12..<17: return "Afternoon"
        case 17..<21: return "Evening"
        default: return "Night"
        }
    }
}

extension HabitCandidate {
    /// The time and days this routine is usually done at, as a run-automatically trigger.
    public var suggestedTrigger: SceneTrigger {
        let days: Set<Int>
        switch dayPattern {
        case .weekdays: days = SceneTrigger.weekdayDays
        case .weekends: days = SceneTrigger.weekendDays
        case .daily: days = SceneTrigger.allDays
        }
        return SceneTrigger(hour: typicalTime.hour, minute: typicalTime.minute, weekdays: days)
    }

    /// "Also run automatically at 9:10 AM on weekdays".
    public var runAutomaticallyText: String {
        let trigger = suggestedTrigger
        // allow-hardcode: UI copy.
        return "Also run automatically at \(trigger.timeText) \(dayPattern.phrase)"
    }
}

@MainActor
public extension SceneAssistant {
    /// The scene draft for a suggestion (same converter as every other producer).
    func draft(for candidate: HabitCandidate, name: String = "") -> SceneDraft {
        SceneDraft.make(name: name, actions: candidate.steps.map { ($0.targetId, $0.command) }, controller: controller)
    }

    /// "You often do this around 09:10 on weekdays: Study Fan on, LS speaker on → input AUX (not saved: …)".
    func summary(for candidate: HabitCandidate) -> String {
        let draft = draft(for: candidate)
        // allow-hardcode: UI copy.
        var text = "You often do this around \(candidate.typicalTime.clockText) \(candidate.dayPattern.phrase): "
            + SceneDraft.stepsText(draft.steps, controller: controller)
        if !draft.unsupported.isEmpty { text += " (not saved: \(draft.unsupported.joined(separator: ", ")))" }
        return text
    }

    /// "Morning study": the time of day plus the room all its devices share (none: just the time of day); never a clash with an existing scene.
    func suggestedName(for candidate: HabitCandidate) -> String {
        var rooms = Set<String>()
        for step in candidate.steps {
            let device = SceneStep.groupName(of: step.targetId).flatMap { controller.briturnMembers(ofGroup: $0).first }
                ?? controller.device(id: step.targetId)
            if let room = device?.room, !room.isEmpty { rooms.insert(room) }
        }
        let part = candidate.typicalTime.dayPart
        let base = rooms.count == 1 ? "\(part) \(rooms.first?.lowercased() ?? "")" : part
        guard let store else { return base }
        // A number suffix would read as a command ("study room 2"), so the one fallback is a word. Still taken: the form shows why.
        // allow-hardcode: UI copy.
        let fallback = "\(base) routine"
        return SceneNaming.problem(name: base, phrases: [], among: store.scenes, parser: parser) == nil ? base
            : (SceneNaming.problem(name: fallback, phrases: [], among: store.scenes, parser: parser) == nil ? fallback : base)
    }

    /// The button path for a suggestion: nil when saved, else why not. The caller then calls `advisor.accept`.
    @discardableResult
    func saveSuggestion(_ candidate: HabitCandidate, named name: String, runAutomatically: Bool = false) -> String? {
        saveActions(named: name, actions: candidate.steps.map { ($0.targetId, $0.command) },
                    triggers: runAutomatically ? [candidate.suggestedTrigger] : [])
    }

    /// The card's save: on success the suggestion leaves the list. When the saved scene is not the routine itself
    /// (a step could not be saved, or lights collapsed into a group step) the routine would be mined again, so it is dismissed for good.
    @discardableResult
    func saveSuggestion(_ candidate: HabitCandidate, named name: String, advisor: HabitAdvisor, runAutomatically: Bool = false) -> String? {
        let draft = draft(for: candidate)
        if let problem = saveSuggestion(candidate, named: name, runAutomatically: runAutomatically) { return problem }
        if draft.unsupported.isEmpty, draft.steps.count == candidate.steps.count {
            advisor.accept(candidate)
        } else {
            advisor.dismiss(candidate)
        }
        return nil
    }
}
