// The one name -> roster-id matching rule, used by the desktop store and the
// iOS app. BLE ids are peripheral UUIDs (no MAC), so a BLE light is tied to a
// WiFi/cloud light by the advert-name suffix (IOTWF577 -> an id ending "577").

import Foundation

public enum BLENameMatch {
    /// Advert-name prefixes (compared uppercased) whose remainder is the id suffix, in match order.
    public static let namePrefixes = ["IOTWF", "LEDNETWF", "IOTBT"]

    /// A match: the chosen candidate and how many candidates shared the suffix
    /// (more than one means the advert name was ambiguous).
    public struct Result: Equatable {
        public let id: String
        public let hitCount: Int
    }

    /// Matches one heard light to a candidate id.
    ///
    /// - Parameters:
    ///   - advertName: the BLE local name.
    ///   - lightID: the light's own BLE id ("ble-<uuid>"), so its existing claims do not count against it.
    ///   - candidates: the ids a light may be attached to.
    ///   - claimed: candidate id -> BLE ids already attached to it.
    /// - Returns: nil when nothing matches. With several hits the one no other
    ///   peripheral has claimed wins, else the first by id (stable).
    public static func match(advertName: String, lightID: String, candidates: [String],
                             claimed: [String: [String]]) -> Result? {
        let name = advertName.uppercased()
        for prefix in namePrefixes where name.hasPrefix(prefix) {
            let suffix = String(name.dropFirst(prefix.count)).lowercased()
            guard !suffix.isEmpty else { continue }
            let hits = candidates.filter { $0.lowercased().hasSuffix(suffix) }
            if hits.count > 1 {
                // The advert name only carries a short tail: several ids can share it.
                let sorted = hits.sorted()
                let unclaimed = sorted.first { cand in (claimed[cand] ?? []).allSatisfy { $0 == lightID } }
                return Result(id: unclaimed ?? sorted[0], hitCount: hits.count)
            }
            if let hit = hits.first { return Result(id: hit, hitCount: 1) }
        }
        return nil
    }
}
