// baseline-guard:allow new source file, no prior baseline
// The warm and cool white endpoints the Mac app needs to show a Briturn light's real colour.
// The iPhone/iPad read them from asset colour sets; the Mac has no asset catalog, so they ship
// as MacTheme.plist in the app's Resources (copied by scripts/build-standalone.sh).
import BriturnCloud
import Foundation

public enum MacTheme {
    public static let resourceName = "MacTheme"
    public static let resourceExtension = "plist"
    public static let warmKey = "WarmWhite"
    public static let coolKey = "CoolWhite"
    private static let channelKeys = (red: "r", green: "g", blue: "b")

    /// Warm and cool white as RGB; nil when the plist is not in the bundle (for example `swift run`)
    /// or does not parse, so white lights then fall back to the neutral on look.
    public static let endpoints: (warm: BriturnRGB, cool: BriturnRGB)? = {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: resourceExtension),
              let data = try? Data(contentsOf: url) else { return nil }
        return endpoints(from: data)
    }()

    /// Parses a MacTheme plist; nil if either endpoint is missing or has a channel outside 0...1.
    public static func endpoints(from data: Data) -> (warm: BriturnRGB, cool: BriturnRGB)? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let warm = colour(root[warmKey]), let cool = colour(root[coolKey]) else { return nil }
        return (warm, cool)
    }

    private static func colour(_ value: Any?) -> BriturnRGB? {
        guard let dict = value as? [String: Any],
              let red = dict[channelKeys.red] as? Double,
              let green = dict[channelKeys.green] as? Double,
              let blue = dict[channelKeys.blue] as? Double,
              [red, green, blue].allSatisfy({ (0...1).contains($0) }) else { return nil }
        return BriturnRGB(red: red, green: green, blue: blue)
    }
}
