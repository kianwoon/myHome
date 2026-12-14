import Foundation

/// Suggests which room a light group belongs in, from the names alone and with no word lists:
/// both names are lowercased and split into word tokens, and a room scores the number of tokens it
/// shares with the group. Only the strictly highest score is a suggestion; a tie or no shared
/// token suggests nothing, so a user is never nudged toward a guess.
public enum RoomSuggestion {
    /// The room name to suggest for `groupName`, or nil when no room is the clear best match.
    public static func suggest(groupName: String, rooms: [String]) -> String? {
        let wanted = tokens(groupName)
        guard !wanted.isEmpty else { return nil }
        var best: (room: String, score: Int)?
        var tied = false
        var seen = Set<String>()
        for room in rooms where seen.insert(room).inserted {
            let score = wanted.intersection(tokens(room)).count
            guard score > 0 else { continue }
            if let top = best, score == top.score {
                tied = true
            } else if best == nil || score > best!.score {
                best = (room, score)
                tied = false
            }
        }
        return tied ? nil : best?.room
    }

    /// The distinct lowercase alphanumeric words of `name`.
    static func tokens(_ name: String) -> Set<String> {
        Set(name.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
    }
}
