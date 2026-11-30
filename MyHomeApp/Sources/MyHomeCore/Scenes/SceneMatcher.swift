// baseline-guard:allow new source file, no prior baseline
// Decides whether an utterance IS a scene call. Deliberately strict: the
// whole normalised utterance must equal a scene name or phrase, optionally
// wrapped in one lead word ("start study") and/or one trail word ("study
// mode"). No fuzzy or partial matching — "turn off study fan" and "study
// fan on" are device commands and must reach the normal pipeline.
import Foundation

public struct SceneVocabulary: Sendable {
    /// Words that may precede a scene name ("start study").
    public var leadWords: Set<String>
    /// Words that may follow it ("study mode").
    public var trailWords: Set<String>

    public init(leadWords: Set<String>, trailWords: Set<String>) {
        self.leadWords = leadWords
        self.trailWords = trailWords
    }

    // allow-hardcode: spoken function words around a scene name (vocabulary, not a matching oracle).
    public static let standard = SceneVocabulary(
        leadWords: ["start", "run", "activate", "begin"],
        trailWords: ["mode", "scene", "time"])
}

public struct SceneMatcher: Sendable {
    public var vocabulary: SceneVocabulary

    public init(vocabulary: SceneVocabulary = .standard) {
        self.vocabulary = vocabulary
    }

    /// The scene the utterance names, or nil. The longest matching name or
    /// phrase wins; a tie goes to the scene listed first.
    public func match(_ utterance: String, in scenes: [HomeScene]) -> HomeScene? {
        let spoken = Self.tokens(utterance)
        guard !spoken.isEmpty else { return nil }
        let variants = self.variants(of: spoken)
        var best: (scene: HomeScene, length: Int)?
        for scene in scenes {
            for candidate in ([scene.name] + scene.phrases).map(Self.tokens) where !candidate.isEmpty {
                guard variants.contains(candidate), candidate.count > (best?.length ?? 0) else { continue }
                best = (scene, candidate.count)
            }
        }
        return best?.scene
    }

    /// The utterance as spoken, without its lead word, without its trail
    /// word, and without both; a variant never comes out empty.
    private func variants(of spoken: [String]) -> [[String]] {
        var results = [spoken]
        let dropLead = spoken.count > 1 && vocabulary.leadWords.contains(spoken[0])
        let dropTrail = spoken.count > 1 && vocabulary.trailWords.contains(spoken[spoken.count - 1])
        if dropLead { results.append(Array(spoken.dropFirst())) }
        if dropTrail { results.append(Array(spoken.dropLast())) }
        if dropLead, dropTrail, spoken.count > 2 { results.append(Array(spoken.dropFirst().dropLast())) }
        return results
    }

    /// Canonical (folded, punctuation-free) tokens; NOT singularised, so
    /// "study" never equals "studies" by accident.
    static func tokens(_ text: String) -> [String] {
        TextNormalizer.rawTokens(text)
    }
}
