// baseline-guard:allow new source file, no prior baseline
// What may be saved as a scene's name or phrase. SceneMatcher runs before the
// parser and the housekeeper, so a name that IS a command ("turn off the
// fan"), a "yes"/"no", or a state question would hijack that sentence for
// good: it is refused here, with a reason short enough to speak. One check
// for every save path (the model's tools, "save that as …", the button).
import Foundation

public enum SceneNaming {
    /// nil when `name` and `phrases` may be saved; otherwise why not.
    /// `excluding` is the scene being edited (it may keep its own words).
    public static func problem(name: String, phrases: [String], among scenes: [HomeScene], excluding: UUID? = nil,
                               parser: VoiceCommandParser) -> String? {
        let candidates = [(name, true)] + phrases.map { ($0, false) }
        var seen: [[String]] = []
        for (text, isName) in candidates {
            let tokens = SceneMatcher.tokens(text)
            let label = "\u{201C}\(text.trimmingCharacters(in: .whitespacesAndNewlines))\u{201D}"
            // allow-hardcode: spoken UI copy (the reasons a name or phrase is refused).
            guard !tokens.isEmpty else { return isName ? "A scene needs a name." : "A phrase can't be empty." }
            switch parser.parse(text) {
            case .unknown: break
            case .confirm, .cancel: return "\(label) is what you say to answer a question, so it can't name a scene."
            case .command, .status, .stateQuery: return "\(label) is already a command or question, so it can't name a scene."
            }
            if seen.contains(tokens) { return "\(label) is used twice in this scene." }
            seen.append(tokens)
            for other in scenes where other.id != excluding {
                let theirs = ([other.name] + other.phrases).map(SceneMatcher.tokens)
                if theirs.contains(tokens) { return "\(label) already belongs to the scene \(other.displayName)." }
            }
        }
        return nil
    }

    /// Display form of a spoken name: first letter capitalised, the rest as spoken.
    public static func titled(_ spoken: String) -> String {
        let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }
}

/// "save that as study mode" / "save this as good night": the explicit way to
/// name what was just done. Deterministic (no model), so it works with or
/// without the housekeeper.
public struct SceneSaveRequest: Equatable, Sendable {
    public var name: String

    // allow-hardcode: spoken function words of the "save that as …" sentence (vocabulary, not a matching oracle).
    static let verbs: Set<String> = ["save", "store", "keep", "remember"]
    static let objects: Set<String> = ["that", "this", "it"]
    static let filler: Set<String> = ["a", "an", "the", "new", "scene", "called", "named"]

    public static func parse(_ utterance: String, vocabulary: SceneVocabulary = .standard) -> SceneSaveRequest? {
        let tokens = TextNormalizer.rawTokens(utterance)
        guard tokens.count >= 4, verbs.contains(tokens[0]), objects.contains(tokens[1]), tokens[2] == "as" else { return nil }
        var rest = Array(tokens.dropFirst(3))
        while let first = rest.first, filler.contains(first), rest.count > 1 { rest.removeFirst() }
        // "study mode" names the scene "study": the matcher accepts the trail word anyway.
        if rest.count > 1, let last = rest.last, vocabulary.trailWords.contains(last) { rest.removeLast() }
        guard !rest.isEmpty else { return nil }
        return SceneSaveRequest(name: SceneNaming.titled(rest.joined(separator: " ")))
    }
}
