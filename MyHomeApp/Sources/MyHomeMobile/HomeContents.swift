import Foundation

/// What a set of items holds, counted by type with the Rooms | Types picker's own naming
/// (`HomeTypeGroup.kind(of:types:)`): "2 lights", "3 lights · Fans ×1". A light group counts its
/// lights, as the card's glyphs do; every other item counts one. Types are listed most numerous
/// first (ties keep the Types picker's order), and a configured type name is shown as written.
struct HomeContents: Equatable {
    struct Entry: Equatable {
        let kind: HomeTypeGroup.Kind
        let count: Int
    }

    let entries: [Entry]

    init(_ items: [HomeItem], types: [String: String]) {
        let counted = HomeTypeGroup.build(items, types: types).enumerated().map { index, group in
            (index: index, entry: Entry(kind: group.kind, count: group.items.reduce(0) { $0 + Self.count(of: $1) }))
        }
        entries = counted.sorted { lhs, rhs in
            lhs.entry.count != rhs.entry.count ? lhs.entry.count > rhs.entry.count : lhs.index < rhs.index
        }
        .map(\.entry)
    }

    private static func count(of item: HomeItem) -> Int {
        if case .lights(let group) = item { return group.rows.count }
        return 1
    }

    /// At most `maxTypes` entries, then "+N more" where N is how many types were left out; nil
    /// when there is nothing to list.
    func text(maxTypes: Int, singular: [String: String] = [:]) -> String? {
        guard !entries.isEmpty else { return nil }
        var parts = entries.prefix(max(1, maxTypes)).map { Self.phrase($0, singular: singular) }
        let hidden = entries.count - parts.count
        if hidden > 0 { parts.append(String(localized: "rooms.contents.more \(hidden)")) }
        return parts.dropFirst().reduce(parts[0]) { String(localized: "rooms.contents.join \($0) \($1)") }
    }

    /// A configured type reads "1 fan" / "3 fans" (lower-cased, the singular from config when the
    /// count is one); with no singular configured for it, "Fans ×1".
    private static func phrase(_ entry: Entry, singular: [String: String]) -> String {
        let count = entry.count
        switch entry.kind {
        case .lights: return String(localized: "rooms.contents.lights \(count)")
        case .speakers: return String(localized: "rooms.contents.speakers \(count)")
        case .other: return String(localized: "rooms.contents.other \(count)")
        case .named(let name):
            guard let one = singular[name] else { return String(localized: "rooms.contents.named \(name) \(count)") }
            let word = (count == 1 ? one : name).localizedLowercase
            return String(localized: "rooms.contents.counted \(count) \(word)")
        }
    }
}
