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

    /// The reply key of when each device's last advert was heard: `{id: seconds since 1970}`. A device
    /// is listed when it was heard at all, even beyond the heard window, so the app can apply its own
    /// longer hold; `nearby` keeps listing only the devices inside the window.
    public static let nearbyHeardKey = "heard"
    /// Roster ids of the devices this bridge holds Bluetooth keys for (heard or not).
    public static let bluetoothCapableKey = "bluetooth"

    /// The command that reads a device's values over Bluetooth (Check again; with taps, the only
    /// Bluetooth read). Reply: `ok` with `dps` and `via: "bluetooth"`, or a failure.
    public static let bluetoothStatusCommand = "tuyabtstatus"

    /// Roster ids of the devices whose uuid the Bluetooth router hears right now, and when each was
    /// last heard. Empty when the feature is off. Ids and times only: no key or uuid leaves the bridge.
    func handleNearby() async -> TuyaJSONObject {
        guard let bluetooth = deps.tuyaBLE else {
            return Reply.ok([(Self.nearbyReplyKey, .array([])), (Self.nearbyHeardKey, .object(TuyaJSONObject())),
                             (Self.bluetoothCapableKey, .array([]))])
        }
        let nearby = await bluetooth.nearbyUUIDs()
        var ids: [String] = []
        var capable: [String] = []
        var times = TuyaJSONObject()
        for entry in entries() {
            guard let id = entry.id, let uuid = entry.raw["uuid"]?.stringValue, !uuid.isEmpty else { continue }
            if entry.key?.isEmpty == false { capable.append(id) }
            if nearby.contains(uuid) { ids.append(id) }
            if let at = await bluetooth.lastHeard(uuid: uuid) { times[id] = .double(at.timeIntervalSince1970) }
        }
        return Reply.ok([(Self.nearbyReplyKey, .array(ids.sorted().map { .string($0) })),
                         (Self.nearbyHeardKey, .object(times)),
                         (Self.bluetoothCapableKey, .array(capable.sorted().map { .string($0) }))])
    }

    /// One Bluetooth read of a device heard inside the heard window: the values the roster's product
    /// spec can type, keyed by dp id as the cloud keys them. A device that reports none (a fan that
    /// says nothing over Bluetooth) answers `ok` with an empty `dps`. Anything that stops the read
    /// (not heard, no key or uuid, any Bluetooth failure) is a failure reply.
    func handleBluetoothStatus(_ id: String) async -> TuyaJSONObject {
        guard let device = entry(id) else { return Reply.failure(texts(.unknownDevice)) }
        guard let bluetooth = deps.tuyaBLE, let key = device.key, let uuid = device.raw["uuid"]?.stringValue, !uuid.isEmpty,
              await bluetooth.isNearby(uuid: uuid) else { return Reply.failure(texts(.statusFailed)) }
        let isV4 = await bluetooth.advertisedProtocol(uuid: uuid) == TuyaBLEWire.protocolVersion4
        let secKey = isV4 ? await bluetoothSecKey(deviceID: id) : nil
        let credentials = TuyaBLECredentials(deviceID: id, localKey: key, uuid: uuid, secKey: secKey)
        let points: [TuyaBLEDataPoint]
        do { points = try await bluetooth.status(credentials: credentials) } catch {
            return Reply.failure(texts(.statusFailed))
        }
        let spec = device.raw["spec"]?.objectValue
        var dps = TuyaJSONObject()
        for point in points {
            let dpId = String(point.id)
            let described = spec?[dpId]?.objectValue
            let range = (described?["values"]?.objectValue?["range"]?.arrayValue ?? []).compactMap(\.stringValue)
            guard let scalar = TuyaBLECloudDP.scalar(point.value, specType: described?["type"]?.stringValue, enumRange: range)
            else { continue }
            switch scalar {
            case .bool(let flag): dps[dpId] = .bool(flag)
            case .int(let number): dps[dpId] = .int(number)
            case .double(let number): dps[dpId] = .double(number)
            case .string(let text): dps[dpId] = .string(text)
            }
        }
        return Reply.ok([("dps", .object(dps)), ("via", .string(Self.bluetoothSource))])
    }

    /// How a Bluetooth write ended: the device confirmed it (with the reply to serve), the frames went
    /// out but nothing confirmed them, the write failed, or Bluetooth was not tried at all (feature off,
    /// no key or uuid, device not heard, a dp the product spec cannot type).
    enum BluetoothSetResult {
        case confirmed(TuyaJSONObject)
        case notConfirmed
        case failed
        case notTried
    }

    func bluetoothSet(_ device: RosterEntry, _ dps: TuyaJSONObject) async -> BluetoothSetResult {
        guard let bluetooth = deps.tuyaBLE, let id = device.id, let key = device.key,
              let uuid = device.raw["uuid"]?.stringValue, !uuid.isEmpty,
              let points = bluetoothPoints(device, dps) else { return .notTried }
        guard await bluetooth.isNearby(uuid: uuid) else { return .notTried }
        // Protocol 4 pairs with the cloud's security key; without one the router fails and the
        // local and cloud paths run as before.
        let isV4 = await bluetooth.advertisedProtocol(uuid: uuid) == TuyaBLEWire.protocolVersion4
        let secKey = isV4 ? await bluetoothSecKey(deviceID: id) : nil
        let credentials = TuyaBLECredentials(deviceID: id, localKey: key, uuid: uuid, secKey: secKey)
        do {
            _ = try await bluetooth.set(credentials: credentials, dps: points)
        } catch TuyaBLEError.notConfirmed {
            return .notConfirmed
        } catch {
            return .failed
        }
        // The device confirmed every dp; the reply echoes what was sent, in the request's own terms
        // (an enum goes out as its label, not its wire index).
        return .confirmed(Reply.ok([("dps", .object(dps)), ("confirmed", .bool(true)), ("via", .string(Self.bluetoothSource))]))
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
