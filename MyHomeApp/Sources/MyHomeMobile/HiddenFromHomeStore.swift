import Foundation

/// The Tuya devices the user hid from Home because they had gone quiet (docs/reachability-design.md,
/// state S5), by device id, with the time they were hidden. A hidden device stays in its room and
/// in Settings; it returns to Home by itself when the cloud hears from it after that time
/// (`HomeContext.isHiddenFromHome`). Kept on this device only.
@MainActor
final class HiddenFromHomeStore: ObservableObject {
    static let defaultsKey = "myhome.hiddenFromHome"

    /// Seconds since 1970 of each hide, by device id.
    @Published private(set) var hiddenAt: [String: Date]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: Self.defaultsKey) as? [String: Double] ?? [:]
        hiddenAt = saved.mapValues { Date(timeIntervalSince1970: $0) }
    }

    /// When the device was hidden; nil when it is not.
    func hiddenDate(_ deviceID: String) -> Date? { hiddenAt[deviceID] }

    func hide(_ deviceID: String, at date: Date = Date()) {
        hiddenAt[deviceID] = date
        save()
    }

    func unhide(_ deviceID: String) {
        guard hiddenAt.removeValue(forKey: deviceID) != nil else { return }
        save()
    }

    private func save() {
        defaults.set(hiddenAt.mapValues(\.timeIntervalSince1970), forKey: Self.defaultsKey)
    }
}
