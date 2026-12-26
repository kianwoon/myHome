import Foundation

/// Tuya countdown dps: a number of seconds that runs down to zero, zero meaning no countdown.
public enum Countdown {
    private static let codeWord = "countdown"
    private static let secondsUnit = "s"

    /// A countdown counted in seconds, which is also what one without a unit counts in. One that
    /// declares another unit (a fan's hours left) is an ordinary number.
    public static func isSeconds(code: String, unit: String?) -> Bool {
        let unit = unit?.lowercased() ?? ""
        return code.lowercased().contains(codeWord) && (unit.isEmpty || unit == secondsUnit)
    }

    /// "Countdown" for the first outlet; any other keeps what its code adds ("Countdown 2",
    /// "Countdown usb1"), so two rows never share a name.
    public static func title(code: String) -> String {
        let words = code.split(separator: "_").filter { $0.lowercased() != codeWord }.joined(separator: " ")
        return words.isEmpty || words == "1" ? "Countdown" : "Countdown \(words)"
    }

    /// Whether a reading of `reported` seconds shows that `sent` was taken `elapsed` seconds ago. The
    /// value runs down as soon as it is set, so it reads a little lower than what was sent. Zero shows
    /// nothing about a length: the countdown may have ended or may never have started.
    public static func shows(sent: Int, reported: Int, elapsed: TimeInterval) -> Bool {
        guard sent > 0 else { return reported == sent }
        let lowest = max(sent - Int(elapsed.rounded(.up)), 1)
        return (lowest...sent).contains(reported)
    }

    /// Whether a countdown of `sent` seconds could already have ended. Sending it again then would
    /// switch the plug a second time.
    public static func mayHaveEnded(sent: Int, reported: Int, elapsed: TimeInterval) -> Bool {
        sent > 0 && reported == 0 && elapsed >= TimeInterval(sent)
    }
}
