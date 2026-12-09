// The Cast registry value the DeviceStore publishes. The Cast protocol code,
// persistence and value types (CastReading, CastConfigurationStore) live in the
// shared CastControl target.
import Foundation
@_exported import CastControl

public struct CastRegistry {
    public var records: [String: CastSpeakerRecord] = [:]
    public var readings: [String: CastReading] = [:]
    var makeClient: (CastSpeakerRecord) throws -> any CastClientProtocol = { record in
        try CastSwiftClient(record: record, timeout: CastConfig.fromDefaults().requestTimeout)
    }
    var gates: [String: KEFSerialGate] = [:]
    var volumeTokens: [String: Int] = [:]
    var visible: Set<String> = []
    var config: CastConfig = .fromDefaults()
    var persistence = CastConfigurationStore()
    var radio = CastRadioStore()
    var search: any CastYouTubeSearching = YouTubeSearch()
    public var presets: [CastRadioPreset] = CastRadioStore().load()

    /// Roster-shaped devices. `ip` stays EMPTY so no Tuya/Briturn path adopts them.
    public var devices: [Device] {
        records.values.sorted { $0.id < $1.id }.map { record in
            let reading = readings[record.id]
            let online = reading?.lastSuccess != nil && (reading?.failures ?? 0) == 0
            return Device(id: record.id, name: record.name, ip: "", version: nil,
                          category: CastProtocol.category, group: nil, online: online, room: record.room)
        }
    }
}
