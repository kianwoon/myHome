import Foundation
import TuyaBLE
import TuyaCloud

/// Security keys already fetched, by device id; a small lock-guarded map, memory only.
final class BluetoothSecKeyCache: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: String] = [:]
    /// Devices the cloud answered for without a usable key: not asked again.
    private var unavailable: Set<String> = []

    func key(for deviceID: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return keys[deviceID]
    }

    func isUnavailable(_ deviceID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return unavailable.contains(deviceID)
    }

    func markUnavailable(_ deviceID: String) {
        lock.lock(); defer { lock.unlock() }
        unavailable.insert(deviceID)
    }

    func store(_ key: String, for deviceID: String) {
        lock.lock(); defer { lock.unlock() }
        keys[deviceID] = key
    }
}

/// The Bluetooth-first step of `set` (see NativeBridge+Device.swift). A nearby device is written
/// over Bluetooth LE before the local and cloud paths; only a write the device itself reported
/// back counts. Every other outcome (feature off, no key or uuid, device not heard, a dp the
/// product spec cannot type, any Bluetooth failure) returns nil and the existing order runs
/// untouched.
extension NativeBridge {
    /// The `via` tag of a reply served over Bluetooth.
    public static let bluetoothSource = "bluetooth"

    /// The command (and reply key) the desktop polls for the devices heard over Bluetooth.
    public static let nearbyCommand = "tuyanearby"
    public static let nearbyReplyKey = "nearby"

    /// Roster ids of the devices whose uuid the Bluetooth router hears right now. Empty when the
    /// feature is off. Ids only: no key or uuid leaves the bridge.
    func handleNearby() async -> TuyaJSONObject {
        guard let bluetooth = deps.tuyaBLE else { return Reply.ok([(Self.nearbyReplyKey, .array([]))]) }
        let heard = await bluetooth.nearbyUUIDs()
        let ids = entries().compactMap { entry -> String? in
            guard let id = entry.id, let uuid = entry.raw["uuid"]?.stringValue, heard.contains(uuid) else { return nil }
            return id
        }
        return Reply.ok([(Self.nearbyReplyKey, .array(ids.sorted().map { .string($0) }))])
    }

    func bluetoothSet(_ device: RosterEntry, _ dps: TuyaJSONObject) async -> TuyaJSONObject? {
        guard let bluetooth = deps.tuyaBLE, let id = device.id, let key = device.key,
              let uuid = device.raw["uuid"]?.stringValue, !uuid.isEmpty,
              let points = bluetoothPoints(device, dps) else { return nil }
        guard await bluetooth.isNearby(uuid: uuid) else { return nil }
        // Protocol 4 pairs with the cloud's security key; without one the router fails and the
        // local and cloud paths run as before.
        let isV4 = await bluetooth.advertisedProtocol(uuid: uuid) == TuyaBLEWire.protocolVersion4
        let secKey = isV4 ? await bluetoothSecKey(deviceID: id) : nil
        let credentials = TuyaBLECredentials(deviceID: id, localKey: key, uuid: uuid, secKey: secKey)
        guard (try? await bluetooth.set(credentials: credentials, dps: points)) != nil else { return nil }
        // The device confirmed every dp; the reply echoes what was sent, in the request's own terms
        // (an enum goes out as its label, not its wire index).
        return Reply.ok([("dps", .object(dps)), ("confirmed", .bool(true)), ("via", .string(Self.bluetoothSource))])
    }

    /// The device's security key: cached, else fetched once from the App API. Only a key of
    /// exactly `secKeyLength` bytes is kept; nil on any failure. A cloud answer with no usable key
    /// is remembered (not asked again); a failed call is retried. Never logged.
    private func bluetoothSecKey(deviceID: String) async -> String? {
        if let cached = bluetoothSecKeys.key(for: deviceID) { return cached }
        guard !bluetoothSecKeys.isUnavailable(deviceID),
              case .value(let fetched) = await cloud({ try await $0.deviceSecKey(deviceId: deviceID) }) else { return nil }
        guard let key = fetched, key.utf8.count == TuyaBLECredentials.secKeyLength else {
            bluetoothSecKeys.markUnavailable(deviceID)
            return nil
        }
        bluetoothSecKeys.store(key, for: deviceID)
        return key
    }

    /// Wire data points for every requested dp, typed by the roster's product spec; nil when any
    /// dp cannot be mapped faithfully (the whole set then takes the other paths).
    private func bluetoothPoints(_ device: RosterEntry, _ dps: TuyaJSONObject) -> [TuyaBLEDataPoint]? {
        let spec = device.raw["spec"]?.objectValue
        var points: [TuyaBLEDataPoint] = []
        for member in dps.members {
            let entry = spec?[member.key]?.objectValue
            let range = (entry?["values"]?.objectValue?["range"]?.arrayValue ?? []).compactMap(\.stringValue)
            guard let scalar = Self.bluetoothScalar(member.value),
                  let point = TuyaBLECloudDP.dataPoint(dpId: member.key, scalar: scalar,
                                                       specType: entry?["type"]?.stringValue, enumRange: range)
            else { return nil }
            points.append(point)
        }
        return points.isEmpty ? nil : points
    }

    private static func bluetoothScalar(_ value: TuyaJSON) -> TuyaBLECloudScalar? {
        switch value {
        case .bool(let flag): return .bool(flag)
        case .int(let number): return .int(number)
        case .double(let number): return .double(number)
        case .string(let text): return .string(text)
        default: return nil
        }
    }
}
