// The KEF registry value the DeviceStore publishes. The KEF protocol code and
// value types (KEFReading, KEFWriteOutcome) live in the shared KEFControl target.
import Foundation
@_exported import KEFControl

/// Published KEF state (one value so DeviceStore needs a single property).
public struct KEFRegistry {
    public var records: [String: KEFSpeakerRecord] = [:]
    public var readings: [String: KEFReading] = [:]
    var makeClient: (String) throws -> any KEFClientProtocol = { address in
        try KEFClient(host: address)
    }
    /// One serial gate per speaker; volume tokens implement last-intent-wins.
    var gates: [String: KEFSerialGate] = [:]
    var volumeTokens: [String: Int] = [:]
    /// Speakers currently on screen (refresh at the visible cadence).
    var visible: Set<String> = []
    var config: KEFConfig = .fromDefaults()
    var persistence = KEFConfigurationStore()
    /// Bonjour scan used to find a saved speaker whose DHCP address changed.
    var discover: @Sendable () async -> [KEFDiscoveredSpeaker] = { await KEFDiscovery.discover() }
    /// One shared in-flight re-scan for every speaker that stopped answering.
    var rediscovery: Task<[KEFDiscoveredSpeaker], Never>?
    var lastRediscovery: Date?

    /// Roster-shaped devices. `ip` stays EMPTY on purpose: every Tuya/Briturn
    /// path keys off `hasAddress`, and a KEF speaker must never enter them.
    public var devices: [Device] {
        records.values.sorted { $0.id < $1.id }.map { record in
            let reading = readings[record.id]
            let online = reading?.lastSuccess != nil && (reading?.failures ?? 0) == 0
            return Device(id: record.id, name: record.name, ip: "", version: record.identity.firmware,
                          category: KEFProtocol.category, group: nil, online: online, room: record.room)
        }
    }
}
