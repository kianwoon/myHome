import Foundation

/// What a switch-off may touch: the items to switch, and the ones left on because the user marked
/// them "Keep on". Order is kept.
public struct KeepOnSelection<Element> {
    public let toSwitch: [Element]
    public let kept: [Element]

    public init(toSwitch: [Element], kept: [Element]) {
        self.toSwitch = toSwitch
        self.kept = kept
    }
}

extension KeepOnSelection: Equatable where Element: Equatable {}

public enum KeepOn {
    /// Splits `items` for a bulk switch-off. An item whose `key` is in `keepOn` is kept; every other
    /// one is switched. Pure: the one rule every bulk off (Turn All Off, Turn Room Off, a room or
    /// scene target, voice, Siri) goes through.
    public static func select<Element>(_ items: [Element], key: (Element) -> String,
                                       keepOn: Set<String>) -> KeepOnSelection<Element> {
        var toSwitch: [Element] = []
        var kept: [Element] = []
        for item in items {
            if keepOn.contains(key(item)) { kept.append(item) } else { toSwitch.append(item) }
        }
        return KeepOnSelection(toSwitch: toSwitch, kept: kept)
    }
}
