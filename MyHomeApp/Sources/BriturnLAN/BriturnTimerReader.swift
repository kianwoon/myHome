import Foundation

/// Reads lights' own schedules on a device that may not broadcast (iPhone, iPad): asks the last known
/// addresses who is there, then reads a light only at the address it answered from itself.
public actor BriturnTimerReader {
    private let config: BriturnLANConfig
    private let client: BriturnLANClient
    /// How long an answer to "who is there" is trusted.
    private let trustFor: TimeInterval
    private var located: (at: Date, addresses: [String: String])?
    private var locating: Task<[String: String], Never>?

    public init(config: BriturnLANConfig, trustFor: TimeInterval) {
        self.config = config
        self.trustFor = trustFor
        client = BriturnLANClient(config: config)
    }

    /// The light's slots; nil when it did not answer. `hosts` = every light's last known address.
    public func timers(of id: String, hosts: Set<String>) async -> [BriturnTimerSlot]? {
        guard let address = await addresses(of: id, hosts)[id] else { return nil }
        return try? await client.timers(ip: address).timers
    }

    /// Light id to the address it answers at. Calls during a search join it. A light the last search did not
    /// find is searched for again sooner.
    private func addresses(of id: String, _ hosts: Set<String>) async -> [String: String] {
        if let locating { return await locating.value }
        if let located, Date().timeIntervalSince(located.at) < (located.addresses[id] == nil ? config.discoveryWindow : trustFor) { return located.addresses }
        var direct = config
        direct.broadcastAddresses = hosts.sorted()
        let search = BriturnLANClient(config: direct)
        let task = Task {
            Dictionary(await search.discover().map { ($0.id, $0.ip) }, uniquingKeysWith: { _, latest in latest })
        }
        locating = task
        let found = await task.value
        located = (Date(), found)
        locating = nil
        return found
    }
}
