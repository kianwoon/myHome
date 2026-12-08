import Foundation

/// Turns what a person or a model asked for (an option name, a number on the
/// shown scale) into the raw value a datapoint accepts. Pure: the schema's
/// own options and range decide, nothing here names a device or a dp code.
public enum TuyaControlInput {
    /// The enum option `input` names, as the raw string the cloud accepts.
    /// Matches the raw option or its readable label ("fan_low" / "Fan low"),
    /// ignoring case, accents, and underscores/hyphens vs spaces. nil when no
    /// option matches or the input is blank.
    public static func enumOption(_ input: String, in options: [String]) -> String? {
        let wanted = normalised(input)
        guard !wanted.isEmpty else { return nil }
        if let exact = options.first(where: { $0 == input }) { return exact }
        return options.first { normalised($0) == wanted || normalised(TuyaDPSpec.readable($0)) == wanted }
    }

    /// Case-, accent- and separator-insensitive form used for matching names.
    public static func normalised(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return folded.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

extension TuyaValueRange {
    /// The nearest allowed raw value for a number on the displayed scale: it
    /// is snapped to the range's step and clamped to its ends, but a value
    /// farther outside the range than half a step is refused (nil) so a wrong
    /// number is reported instead of silently moved to an end.
    public func raw(fromDisplay value: Double) -> Int? {
        guard value.isFinite else { return nil }
        let slack = displayStep / 2
        guard value >= displayMin - slack, value <= displayMax + slack else { return nil }
        return snappedRaw(fromDisplay: value)
    }
}
