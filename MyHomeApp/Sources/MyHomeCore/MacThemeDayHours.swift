// The local hours of the Day wallpaper (`dayHours` in MacTheme.plist), read with the shared DayNight rule
// that the iPhone and iPad use with the same hours in GlowTheme.plist.
import Foundation
@_exported import DayNight

extension MacTheme {
    public static let dayHoursKey = "dayHours"

    /// The configured day hours; nil when the plist is not in the bundle or the hours do not parse
    /// (the window then follows the system appearance).
    public static let dayHours: DayHours? = {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: resourceExtension),
              let data = try? Data(contentsOf: url) else { return nil }
        return dayHours(from: data)
    }()

    public static func dayHours(from data: Data) -> DayHours? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let hours = root[dayHoursKey] as? [String: String] else { return nil }
        return DayHours(dictionary: hours)
    }
}
