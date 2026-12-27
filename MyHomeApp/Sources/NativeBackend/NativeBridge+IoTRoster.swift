import Foundation
import TuyaCloud
import TuyaOpenAPI

/// One device of a cloud roster, whichever path listed it: the identity fields
/// the cloud is authoritative for, keyed as the roster stores them. IoT Core
/// carries fields the App API roster lacks (model, product_name), so the merge
/// reads fields by name instead of from either client's own type.
struct CloudRosterDevice {
    let id: String
    let fields: [String: TuyaJSON]

    /// bridge.py: a new entry is named `name or id`, and takes the cloud's category.
    var name: String { fields["name"]?.stringValue ?? "" }
    var category: String { fields["category"]?.stringValue ?? "" }

    init(id: String, fields: [String: TuyaJSON]) {
        self.id = id
        self.fields = fields
    }

    /// An App API device, on the identity fields its roster carries.
    init(_ device: TuyaDevice) {
        self.init(id: device.id, fields: [
            "name": .string(device.name), "key": .string(device.key), "category": .string(device.category),
            "mac": .string(device.mac), "uuid": .string(device.uuid), "product_id": .string(device.productId),
            "icon": .string(device.icon)
        ])
    }

    /// An IoT Core `getdevices` entry; nil without a device id.
    init?(iot object: OAObject) {
        guard let id = object["id"]?.stringValue, !id.isEmpty else { return nil }
        var fields: [String: TuyaJSON] = [:]
        for pair in object.pairs { fields[pair.key] = IoTJSON.tuya(pair.value) }
        self.init(id: id, fields: fields)
    }
}

extension NativeBridge {
    /// The App API roster, or nil when it cannot answer or lists nothing
    /// (bridge.py `_appapi_roster`; the failure itself is the other path's to report).
    func appRoster() async -> [CloudRosterDevice]? {
        guard case .listed(let devices) = await readAppRoster() else { return nil }
        return devices
    }

    private enum AppRosterRead {
        case listed([CloudRosterDevice])
        /// Nothing listed; `unreached` when the request got no answer.
        case nothing(unreached: Bool)
    }

    private func readAppRoster() async -> AppRosterRead {
        guard let account = await appAPI.account() else { return .nothing(unreached: false) }
        do {
            let devices = try await account.devices()
            return devices.isEmpty ? .nothing(unreached: false) : .listed(devices.map(CloudRosterDevice.init))
        } catch {
            return .nothing(unreached: (error as? TuyaCloudError)?.isUnreached == true)
        }
    }

    enum CloudRosterRead {
        case listed([CloudRosterDevice], source: String)
        /// The reply that says why; it carries `unreachedKey` when a path got no answer.
        case failed(TuyaJSONObject)
    }

    /// The roster a cloudsync merges. The App API is the hot path when an account is configured;
    /// IoT Core is the last resort when it cannot answer. Its failure is reported, but a
    /// local credential problem (no key, error 909) is never retried on the App API.
    func cloudRoster() async -> CloudRosterRead {
        var unreached = false
        if appAPI.isConfigured {
            switch await readAppRoster() {
            case .listed(let devices): return .listed(devices, source: Self.appAPISource)
            case .nothing(let missed): unreached = missed
            }
        }
        guard let client = iot.client() else {
            return .failed(cloudFailureReply(texts(.iotNotConfigured), unreached: unreached))
        }
        switch await iotRoster(client) {
        case .value(let devices):
            guard devices.isEmpty else { return .listed(devices, source: Self.iotSource) }
            return .failed(Reply.failure(texts(.syncEmpty), Self.unreachedPairs(unreached)))
        case .failure(let failure):
            if failure.allowsAppAPI, let devices = await appRoster() {
                return .listed(devices, source: Self.appAPISource)
            }
            return .failed(cloudFailureReply(failure.detail, unreached: unreached || failure.isUnreached))
        }
    }

    /// `getdevices` of IoT Core: the roster (possibly empty), or why it failed.
    func iotRoster(_ client: TuyaOpenAPIClient) async -> IoTAttempt<[CloudRosterDevice]> {
        do {
            return .value(try await client.getdevices().compactMap { CloudRosterDevice(iot: $0) })
        } catch {
            return iotFailure(error)
        }
    }

    // MARK: - Rooms

    /// device id -> room name. A roster the App API listed is placed by the App
    /// API; one IoT Core listed goes through the shared dispatch: IoT Core's home
    /// and room endpoints, retried against the App API. An empty map is a valid
    /// answer (a home with no rooms); nil is a failure, which leaves rooms alone.
    /// IoT Core's walk skips what fails without saying so, so it is never complete.
    func roomPlacements(devices: [CloudRosterDevice], source: String) async -> TuyaRoomPlacements? {
        if source == Self.appAPISource {
            return try? await appAPI.account()?.roomPlacements()
        }
        let outcome: RemoteOutcome<TuyaRoomPlacements> = await remote(
            iot: { client in
                switch await self.iotRoomMap(client, devices: devices) {
                case .value(let mapping): return .value(TuyaRoomPlacements(rooms: mapping, complete: false))
                case .failure(let failure): return .failure(failure)
                }
            },
            appAPI: { try await $0.roomPlacements() })
        if case .value(let placements, _) = outcome { return placements }
        return nil
    }

    /// bridge.py `_primary_room_map`: the account uid from the roster (one detail
    /// call when it omits it), then each home's rooms and each room's devices.
    /// A failure to resolve the account or its homes is a miss.
    private func iotRoomMap(_ client: TuyaOpenAPIClient, devices: [CloudRosterDevice]) async -> IoTAttempt<[String: String]> {
        var uid = devices.compactMap { $0.fields["uid"] }.first { $0.isTruthy }?.scalarText
        if uid == nil {
            for device in devices {
                if let detail = try? await client.deviceDetail(device.id), let found = detail["uid"], found.isTruthy {
                    uid = Self.text(found)
                    break
                }
            }
        }
        guard let account = uid, let homes = (try? await client.userHomes(account))?.arrayValue else {
            return .failure(IoTFailure.unusable)
        }
        var mapping: [String: String] = [:]
        for home in homes {
            guard let homeID = home["home_id"].flatMap(Self.text) else { continue }
            guard let rooms = (try? await client.homeRooms(homeID))?["rooms"]?.arrayValue else { continue }
            for room in rooms {
                guard let roomID = room["room_id"].flatMap(Self.text), let name = room["name"]?.stringValue,
                      !name.isEmpty else { continue }
                guard let members = (try? await client.roomDevices(homeID: homeID, roomID: roomID))?.arrayValue else { continue }
                for member in members {
                    if let id = member["id"]?.stringValue, !id.isEmpty { mapping[id] = name }
                }
            }
        }
        return .value(mapping)
    }

    /// Python `str(value)` of an id that is a string or a number.
    private static func text(_ value: OAJSON) -> String? {
        switch value {
        case .string(let text): return text.isEmpty ? nil : text
        case .int(let number): return number == 0 ? nil : String(number)
        default: return nil
        }
    }
}
