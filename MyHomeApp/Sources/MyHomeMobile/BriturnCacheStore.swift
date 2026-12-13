import BriturnCloud
import Foundation

/// Keeps the last good Briturn light list and readings (`BriturnSnapshot`, no credentials) in
/// UserDefaults so the lights can be drawn at the next launch before the cloud answers. The
/// Briturn session itself stays in the Keychain, managed by `BriturnCloudClient`.
struct BriturnCacheStore {
    /// UserDefaults key (an identifier, not a tunable).
    private static let key = "briturn.lightCache.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> BriturnSnapshot? {
        defaults.data(forKey: Self.key).flatMap(BriturnSnapshot.decode)
    }

    func save(_ snapshot: BriturnSnapshot) {
        guard let data = try? snapshot.encoded() else { return }
        defaults.set(data, forKey: Self.key)
    }

    func clear() { defaults.removeObject(forKey: Self.key) }
}
