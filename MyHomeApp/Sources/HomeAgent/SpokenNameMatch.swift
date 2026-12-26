// Which named things a spoken name points at. People say where a thing is as
// well as what it is called ("study room fan" for the "Study Fan" in the
// "Study room"), so the words of the place count too. Exact names come first,
// then names that contain the phrase, then name and place words together;
// a later rule is only tried when the earlier ones find nothing.
import Foundation

public enum SpokenNameMatch {
    public struct Candidate: Equatable, Sendable {
        public let name: String
        /// Where it is (its room); nil when it has no place of its own.
        public let place: String?

        public init(name: String, place: String?) {
            self.name = name
            self.place = place
        }
    }

    /// Indices of the candidates `spoken` names, in the candidates' order.
    public static func indices(of spoken: String, in candidates: [Candidate]) -> [Int] {
        let wanted = fold(spoken)
        guard !wanted.isEmpty else { return [] }
        let exact = candidates.indices.filter { fold(candidates[$0].name) == wanted }
        if !exact.isEmpty { return exact }
        let containing = candidates.indices.filter { fold(candidates[$0].name).contains(wanted) }
        if !containing.isEmpty { return containing }
        let spokenWords = words(wanted)
        guard !spokenWords.isEmpty else { return [] }
        return candidates.indices.filter { index in
            guard let place = candidates[index].place else { return false }
            let placeWords = words(fold(place))
            // Every spoken word must be explained, and at least one by the name alone:
            // the place's own words never pick a thing in it.
            let beyondPlace = spokenWords.subtracting(placeWords)
            return !beyondPlace.isEmpty && beyondPlace.isSubset(of: words(fold(candidates[index].name)))
        }
    }

    /// Case- and accent-insensitive form names are compared in.
    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func words(_ folded: String) -> Set<String> {
        Set(folded.split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }
}
