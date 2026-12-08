import Foundation

/// Text colour input (what a person or a model writes) and its hex form.
extension BriturnColour {
    /// Radix of a hex colour string.
    private static let hexRadix = 16
    /// Digits of the long and short hex forms ("rrggbb", "rgb").
    private static let longHexDigits = 6
    private static let shortHexDigits = 3
    /// Colour components in the "r,g,b" form.
    private static let componentCount = 3

    /// A colour from "#rrggbb", "rrggbb", "0xrrggbb", "#rgb" or "r,g,b"
    /// (comma, semicolon or space separated, each 0...255). nil when the text
    /// is neither, or a channel is out of range.
    public static func parse(_ text: String) -> RGB? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(where: { $0 == "," || $0 == ";" }) || trimmed.contains(" ") {
            return parseChannels(trimmed)
        }
        return parseHex(trimmed)
    }

    /// "#rrggbb" in upper case.
    public static func hex(_ rgb: RGB) -> String {
        let channels = [rgb.red, rgb.green, rgb.blue].map { min(max($0, 0), BriturnControlRange.channelMax) }
        return "#" + channels.map { String(format: "%02X", $0) }.joined()
    }

    private static func parseChannels(_ text: String) -> RGB? {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }).map(String.init)
        let values = parts.compactMap { Int($0) }
        guard parts.count == componentCount, values.count == componentCount,
              values.allSatisfy({ (0...BriturnControlRange.channelMax).contains($0) }) else { return nil }
        return (values[0], values[1], values[2])
    }

    private static func parseHex(_ text: String) -> RGB? {
        var digits = text
        for prefix in ["#", "0x", "0X"] where digits.hasPrefix(prefix) {
            digits = String(digits.dropFirst(prefix.count))
            break
        }
        if digits.count == shortHexDigits { digits = digits.map { "\($0)\($0)" }.joined() }
        guard digits.count == longHexDigits, digits.allSatisfy(\.isHexDigit),
              let value = Int(digits, radix: hexRadix) else { return nil }
        let byte = BriturnControlRange.channelMax + 1
        return (value / (byte * byte), (value / byte) % byte, value % byte)
    }
}
