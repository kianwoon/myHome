import Foundation

/// The names the user gave Briturn lights on this device, keyed by the light's stable id
/// (`BriturnRow.id`). The Briturn cloud client has no rename call, so the name is kept locally: it is
/// shown wherever the light's name shows, and never changes how lights are grouped or identified.
/// Synced between devices through the sync file (`BriturnModel.setAlias` stamps the ledger).
struct LightAliasStore {
    /// UserDefaults key (an identifier, not a tunable).
    static let defaultsKey = "myhome.briturnLightAliases"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> [String: String] {
        defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
    }

    func save(_ aliases: [String: String]) {
        defaults.set(aliases, forKey: Self.defaultsKey)
    }
}
