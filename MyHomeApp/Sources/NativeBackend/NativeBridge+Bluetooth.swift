import Foundation
import TuyaBLE
import TuyaCloud

/// The Bluetooth-first step of `set` (see NativeBridge+Device.swift). A nearby device is written
/// over Bluetooth LE before the local and cloud paths; only a write the device itself reported
/// back counts. Every other outcome (feature off, no key or uuid, device not heard, a dp the
/// product spec cannot type, any Bluetooth failure) returns nil and the existing order runs
/// untouched.
extension NativeBridge {
    /// The `via` tag of a reply served over Bluetooth.
    public static let bluetoothSource = "bluetooth"

    func bluetoothSet(_ device: RosterEntry, _ dps: TuyaJSONObject) async -> TuyaJSONObject? {
        guard let bluetooth = deps.tuyaBLE, let id = device.id, let key = device.key,
              let uuid = device.raw["uuid"]?.stringValue, !uuid.isEmpty,
              let points = bluetoothPoints(device, dps) else { return nil }
        guard await bluetooth.isNearby(uuid: uuid) else { return nil }
        let credentials = TuyaBLECredentials(deviceID: id, localKey: key, uuid: uuid)
        guard (try? await bluetooth.set(credentials: credentials, dps: points)) != nil else { return nil }
        // The device confirmed every dp; the reply echoes what was sent, in the request's own terms
        // (an enum goes out as its label, not its wire index).
        return Reply.ok([("dps", .object(dps)), ("confirmed", .bool(true)), ("via", .string(Self.bluetoothSource))])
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
