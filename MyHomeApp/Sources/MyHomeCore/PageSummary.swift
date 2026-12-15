import Foundation

/// The wording of page subtitles, section headers and offline lines, read from the "phrases"
/// dictionary of MacTheme.plist (same English as the iPhone's Localizable.xcstrings).
/// Counts are formatted with `String(format:)`: `%d` for numbers, `%1$@`/`%2$@` for joins.
public struct PageSummaryPhrases: Equatable {
    public enum Key {
        public static let dictionary = "phrases"
        public static let allOff = "rooms.allOff"
        public static let on = "rooms.status.on"
        public static let allOpen = "rooms.status.allOpen"
        public static let allClosed = "rooms.status.allClosed"
        public static let open = "rooms.status.open"
        public static let closed = "rooms.status.closed"
        public static let offline = "rooms.status.offline"
        public static let join = "rooms.status.join"
        public static let deviceOffline = "tile.offline"
        public static let groupOffline = "tile.offlineOf"
        public static let sectionOnOf = "mac.section.onOf"
        public static let sectionJoin = "mac.section.join"

        public static let all = [allOff, on, allOpen, allClosed, open, closed, offline, join,
                                 deviceOffline, groupOffline, sectionOnOf, sectionJoin]
    }

    public let phrases: [String: String]

    /// nil when any required key is missing.
    public init?(dictionary: [String: Any]) {
        var found: [String: String] = [:]
        for key in Key.all {
            guard let value = dictionary[key] as? String else { return nil }
            found[key] = value
        }
        phrases = found
    }

    /// Parses a whole MacTheme plist's "phrases" dictionary.
    public init?(plist data: Data) {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let dictionary = root[Key.dictionary] as? [String: Any] else { return nil }
        self.init(dictionary: dictionary)
    }

    private func phrase(_ key: String) -> String { phrases[key] ?? "" }

    private func join(_ a: String, _ b: String) -> String {
        String(format: phrase(Key.join), a, b)
    }

    private func joined(_ parts: [String]) -> String {
        parts.dropFirst().reduce(parts.first ?? "") { join($0, $1) }
    }

    /// "N open, N closed", "All open" or "All closed"; nil when no position is read.
    private func positionParts(open: Int, closed: Int) -> [String] {
        if open + closed == 0 { return [] }
        if closed == 0 { return [phrase(Key.allOpen)] }
        if open == 0 { return [phrase(Key.allClosed)] }
        return [String(format: phrase(Key.open), open), String(format: phrase(Key.closed), closed)]
    }

    private func offlineText(_ count: Int) -> String { String(format: phrase(Key.offline), count) }

    /// The iPhone's page summary: the state line, then ", N offline" when any are offline.
    /// `switchable` counts the on/off items; `open`/`closed` the positioned items with a reading.
    public func summary(on: Int, switchable: Int, open: Int, closed: Int, offline: Int) -> String {
        var parts: [String] = []
        if switchable > 0 {
            parts.append(on > 0 ? String(format: phrase(Key.on), on) : phrase(Key.allOff))
        }
        parts += positionParts(open: open, closed: closed)
        if parts.isEmpty { parts = [phrase(Key.allOff)] }
        let state = joined(parts)
        return offline > 0 ? join(state, offlineText(offline)) : state
    }

    /// A section header's detail: "N of M on", the curtain part, "N offline", then `watts`, joined by " · ".
    public func sectionDetail(on: Int, switchableCount: Int, open: Int, closed: Int, offline: Int,
                              watts: String?) -> String {
        var parts: [String] = []
        if switchableCount > 0 { parts.append(String(format: phrase(Key.sectionOnOf), on, switchableCount)) }
        let position = positionParts(open: open, closed: closed)
        if !position.isEmpty { parts.append(joined(position)) }
        if offline > 0 { parts.append(offlineText(offline)) }
        if let watts = watts { parts.append(watts) }
        let separator = phrase(Key.sectionJoin)
        return parts.joined(separator: separator)
    }

    /// A light group's offline line: nil when no member is offline, "Offline" for a lone light,
    /// else "1 of 2 offline".
    public func groupOfflineText(offline: Int, of total: Int) -> String? {
        if offline <= 0 { return nil }
        if total <= 1 { return deviceOfflineText }
        return String(format: phrase(Key.groupOffline), offline, total)
    }

    /// The offline wording of a single device.
    public var deviceOfflineText: String { phrase(Key.deviceOffline) }
}

extension MacTheme {
    /// The phrases bundled with the app; nil when MacTheme.plist or its "phrases" dictionary is missing or incomplete.
    public static let phrases: PageSummaryPhrases? = {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: resourceExtension),
              let data = try? Data(contentsOf: url) else { return nil }
        return PageSummaryPhrases(plist: data)
    }()
}
