import Foundation

/// Pure selections over page rows used by the Mac window's toolbar: which rows "Turn Room Off"
/// switches, and which rows the search field suggests. The on/off rule and the title come from
/// the caller, so nothing here knows how the store decides either.
public enum HomeEntryQueries {
    /// The rows that are on, in page order: the ones "Turn Room Off" switches off.
    public static func entriesToTurnOff(in entries: [HomeEntry], isOn: (HomeEntry) -> Bool) -> [HomeEntry] {
        entries.filter(isOn)
    }

    /// How many devices those rows switch (a light group counts its lights).
    public static func deviceCount(of entries: [HomeEntry]) -> Int {
        entries.reduce(0) { $0 + $1.members.count }
    }

    /// Rows whose title contains the query, ignoring case, accents and surrounding spaces.
    /// An empty query matches nothing. Titles that start with the query come first; otherwise
    /// the incoming order is kept.
    public static func matches(_ entries: [HomeEntry], query: String, title: (HomeEntry) -> String) -> [HomeEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let hits = entries.compactMap { entry -> (entry: HomeEntry, prefix: Bool)? in
            let name = title(entry)
            guard let range = name.range(of: needle, options: options) else { return nil }
            return (entry, range.lowerBound == name.startIndex)
        }
        return hits.filter(\.prefix).map(\.entry) + hits.filter { !$0.prefix }.map(\.entry)
    }
}
