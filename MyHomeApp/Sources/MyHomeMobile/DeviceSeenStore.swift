import Foundation

/// When this app last saw each Tuya device online, by device id. The app API's device list is only
/// read for the online flag (no last-online time is decoded from it), so the time is the app's own
/// record: stamped on every home refresh that lists the device online, and kept across launches. A
/// device the app never saw online has no entry, and nothing is shown for it.
struct DeviceSeenStore {
    /// UserDefaults key (an identifier, not a tunable).
    static let defaultsKey = "myhome.tuyaLastSeenOnline"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> [String: Date] {
        let stored = defaults.dictionary(forKey: Self.defaultsKey) as? [String: Double] ?? [:]
        return stored.mapValues { Date(timeIntervalSince1970: $0) }
    }

    func save(_ seen: [String: Date]) {
        defaults.set(seen.mapValues(\.timeIntervalSince1970), forKey: Self.defaultsKey)
    }
}
