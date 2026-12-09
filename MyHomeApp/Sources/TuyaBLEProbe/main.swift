// Tuya BLE probe (milestone M1). Subcommands:
//   TuyaBLEProbe scan <seconds> [--keys <file>]
//   TuyaBLEProbe status --keys <file> --device <id-or-name> [--seconds N]
//   TuyaBLEProbe set --keys <file> --device <id-or-name> --dp <n> --value <json> [--seconds N]
//   TuyaBLEProbe gatt --peripheral <id from scan>      (lists services/characteristics; no writes)
// The keys file is a JSON array of {name,id,key,uuid} plus an optional "secKey" (protocol 4,
// Security V2) and must be mode 0600 (nothing wider). Key fields are never printed.
// `status` and `set` talk to a real device.
import Foundation
import TuyaBLE

struct KeyEntry: Decodable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let name: String
    let id: String
    let key: String
    let uuid: String
    let secKey: String?

    // `key` and `secKey` are secrets: never part of print, debugPrint or dump.
    var description: String { "KeyEntry(name: \(name), key: <redacted>, secKey: <redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [Mirror.Child](), displayStyle: .struct) }
}

/// Default waits, in seconds, used when the matching flag is absent. They are CLI
/// parsing defaults only; the library takes every duration from its caller.
enum ProbeDefaults {
    static let findTimeout: Double = 20
    static let connectTimeout: Double = 20
    static let responseTimeout: Double = 10
    static let confirmTimeout: Double = 10
    static let statusWindow: Double = 5
    static let disconnectTimeout: Double = 5
    /// Longest permission bits a keys file may have (owner read/write only).
    static let allowedPermissions = 0o600
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let usage = """
    usage:
      TuyaBLEProbe scan <seconds> [--keys <file>]
      TuyaBLEProbe status --keys <file> --device <id-or-name> [--seconds N]
      TuyaBLEProbe set --keys <file> --device <id-or-name> --dp <n> --value <json> [--seconds N]
      TuyaBLEProbe gatt --peripheral <id from scan>
    status and set also take --peripheral <id from scan> to skip the advert search
    protocol 4: --protocol 3|4 (with --peripheral; default 4 when the keys entry has a secKey, else 3),
    --di-marker 0x40|0x20 (device-info frame marker, default 0x40),
    --di-capacity <n> (device-info capacity announced, default \(TuyaBLEWire.fragmentSize); the Tuya app sends 243)
    optional waits (seconds): --find-timeout \(ProbeDefaults.findTimeout) --connect-timeout \(ProbeDefaults.connectTimeout) \
    --response-timeout \(ProbeDefaults.responseTimeout) --confirm-timeout \(ProbeDefaults.confirmTimeout); \
    --seconds defaults to \(ProbeDefaults.statusWindow)
    """

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { fail(usage, code: 2) }
arguments.removeFirst()

/// Flags (`--name value`) plus positional arguments.
var flags: [String: String] = [:]
var positional: [String] = []
var cursor = 0
while cursor < arguments.count {
    let item = arguments[cursor]
    if item.hasPrefix("--") {
        guard cursor + 1 < arguments.count else { fail("missing value for \(item)\n\(usage)", code: 2) }
        flags[item] = arguments[cursor + 1]
        cursor += 2
    } else {
        positional.append(item)
        cursor += 1
    }
}

func seconds(_ flag: String, default fallback: Double) -> Double {
    guard let text = flags[flag] else { return fallback }
    guard let value = Double(text), value >= 0, (try? TuyaBLETimeout.nanoseconds(value)) != nil else {
        fail("\(flag) must be a finite number of seconds", code: 2)
    }
    return value
}

func loadKeys(_ path: String) -> [KeyEntry] {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
          let permissions = attributes[.posixPermissions] as? Int else { fail("cannot read \(path)") }
    guard permissions & ~ProbeDefaults.allowedPermissions == 0 else {
        fail("refusing to read \(path): permissions are wider than 0600 (run chmod 600 on it)")
    }
    guard let data = FileManager.default.contents(atPath: path),
          let entries = try? JSONDecoder().decode([KeyEntry].self, from: data) else {
        fail("\(path) is not a JSON array of {name,id,key,uuid[,secKey]}")
    }
    return entries
}

/// `--di-marker 0x40` (or `40`): the device-info frame marker, `version << 4`.
func deviceInfoMarker() -> UInt8 {
    guard let text = flags["--di-marker"] else { return TuyaBLEWire.defaultDeviceInfoMarker }
    let digits = text.lowercased().hasPrefix("0x") ? String(text.dropFirst(2)) : text
    guard let marker = UInt8(digits, radix: 16), marker != 0, marker & TuyaBLEWire.headerMarkerLowMask == 0 else {
        fail("--di-marker must be a hex byte with a clear low nibble, e.g. 0x40 or 0x20", code: 2)
    }
    return marker
}

func deviceInfoCapacity() -> UInt16 {
    guard let text = flags["--di-capacity"] else { return UInt16(TuyaBLEWire.fragmentSize) }
    guard let capacity = UInt16(text) else { fail("--di-capacity must be a number from 0 to 65535", code: 2) }
    return capacity
}

/// `--protocol` applies with `--peripheral` (otherwise the advert says). Default: protocol 4 when the
/// entry has a secKey, protocol 3 otherwise.
func protocolVersion(for entry: KeyEntry) -> UInt8 {
    guard let text = flags["--protocol"] else {
        return entry.secKey == nil ? TuyaBLEWire.supportedProtocolVersion : TuyaBLEWire.protocolVersion4
    }
    guard let version = UInt8(text), version == TuyaBLEWire.supportedProtocolVersion || version == TuyaBLEWire.protocolVersion4 else {
        fail("--protocol must be 3 or 4", code: 2)
    }
    return version
}

let transport = TuyaBLECentralTransport(disconnectTimeout: ProbeDefaults.disconnectTimeout)
let config = TuyaBLEConfig(findTimeout: seconds("--find-timeout", default: ProbeDefaults.findTimeout),
                           connectTimeout: seconds("--connect-timeout", default: ProbeDefaults.connectTimeout),
                           responseTimeout: seconds("--response-timeout", default: ProbeDefaults.responseTimeout),
                           confirmTimeout: seconds("--confirm-timeout", default: ProbeDefaults.confirmTimeout))

func describe(_ value: TuyaBLEDPValue) -> String {
    switch value {
    case .bool(let flag): return "bool \(flag)"
    case .value(let number): return "value \(number)"
    case .enum(let number): return "enum \(number)"
    case .string(let text): return "string \(text)"
    case .raw(let bytes): return "raw \(bytes.map { String(format: "%02x", $0) }.joined())"
    case .bitmap(let bytes): return "bitmap \(bytes.map { String(format: "%02x", $0) }.joined())"
    }
}

func printDataPoints(_ dataPoints: [TuyaBLEDataPoint]) {
    if dataPoints.isEmpty { print("(no data points)") }
    for dp in dataPoints { print("dp \(dp.id): \(describe(dp.value))") }
}

func connect(_ entries: [KeyEntry]) async -> TuyaBLESession {
    guard let device = flags["--device"] else { fail("--device is required\n\(usage)", code: 2) }
    guard let entry = entries.first(where: { $0.id == device || $0.name == device }) else {
        fail("no entry for --device in the keys file")
    }
    let credentials = TuyaBLECredentials(deviceID: entry.id, localKey: entry.key, uuid: entry.uuid, secKey: entry.secKey)
    guard credentials.secKeyIsValid else { fail("secKey for \(entry.name) must be exactly \(TuyaBLECredentials.secKeyLength) bytes") }
    let handshake = TuyaBLEHandshake(deviceInfoMarker: deviceInfoMarker(), deviceInfoCapacity: deviceInfoCapacity())
    do {
        // --peripheral skips the advert search (the CoreBluetooth id printed by `scan`).
        let session = try await TuyaBLESession.connect(credentials: credentials, transport: transport,
                                                       config: config, peripheralID: flags["--peripheral"],
                                                       protocolVersion: protocolVersion(for: entry), handshake: handshake)
        print("logged in to \(entry.name)")
        return session
    } catch {
        fail("connect failed: \(error)")
    }
}

func scan(_ duration: Double, names: [String: String]) async {
    var last: [String: TuyaBLEAdvertDecoding] = [:]
    var heard = 0
    let listener = Task {
        for await report in transport.adverts() {
            let decoding = TuyaBLEAdvertDecoder.decode(report.advertisement)
            guard last[report.peripheralID] != decoding else { continue }
            if last[report.peripheralID] == nil { heard += 1 }
            last[report.peripheralID] = decoding
            switch decoding {
            case .notTuya: break
            case .supported(let info):
                let name = names[info.deviceUUID].map { " name=\($0)" } ?? ""
                print("\(report.peripheralID) rssi=\(report.rssi) A201 v\(info.protocolVersion) bound=\(info.bound)\(name)")
            case .protocol4(let info):
                let name = names[info.deviceUUID].map { " name=\($0)" } ?? ""
                print("\(report.peripheralID) rssi=\(report.rssi) FD50 v4 uuid=\(info.deviceUUID) bound=\(info.bound) "
                      + "securityV2Supported=\(info.securityV2Supported) securityV2Enabled=\(info.securityV2Enabled)\(name)")
            case .protocol4Incomplete:
                print("\(report.peripheralID) rssi=\(report.rssi) FD50 v4 incomplete (no scan response yet)")
            case .unsupported(let reason):
                print("\(report.peripheralID) rssi=\(report.rssi) unsupported(\(reason))")
            case .undecodable(let stage):
                print("\(report.peripheralID) rssi=\(report.rssi) undecodable(\(stage))")
            }
        }
    }
    try? await Task.sleep(nanoseconds: (try? TuyaBLETimeout.nanoseconds(duration)) ?? 0)
    listener.cancel()
    print(heard == 0 ? "no Tuya adverts heard (Bluetooth off or unauthorized, or nothing nearby)"
                     : "heard \(heard) Tuya advertiser(s)")
}

switch command {
case "scan":
    guard let text = positional.first, let duration = Double(text), duration >= 0, (try? TuyaBLETimeout.nanoseconds(duration)) != nil else {
        fail("scan duration must be a finite number of seconds\n\(usage)", code: 2)
    }
    var names: [String: String] = [:]
    if let path = flags["--keys"] { for entry in loadKeys(path) { names[entry.uuid] = entry.name } }
    await scan(duration, names: names)
case "gatt":
    guard let peripheral = flags["--peripheral"] else { fail("--peripheral is required\n\(usage)", code: 2) }
    do {
        for service in try await transport.inspectGATT(peripheral, timeout: config.connectTimeout) {
            print("service \(service.uuid)")
            for characteristic in service.characteristics {
                print("  characteristic \(characteristic.uuid) [\(characteristic.properties.joined(separator: ", "))]")
            }
        }
    } catch {
        fail("gatt failed: \(error)")
    }
case "status":
    guard let path = flags["--keys"] else { fail("--keys is required\n\(usage)", code: 2) }
    let session = await connect(loadKeys(path))
    do {
        printDataPoints(try await session.status(window: seconds("--seconds", default: ProbeDefaults.statusWindow)))
    } catch {
        await session.disconnect()
        fail("status failed: \(error)")
    }
    await session.disconnect()
case "set":
    guard let path = flags["--keys"], let dpText = flags["--dp"], let dp = UInt8(dpText), let valueText = flags["--value"] else {
        fail("--keys, --dp (0-255) and --value are required\n\(usage)", code: 2)
    }
    guard let json = try? JSONSerialization.jsonObject(with: Data(valueText.utf8), options: [.fragmentsAllowed]) else {
        fail("--value must be JSON (true, 20, \"text\")", code: 2)
    }
    let session = await connect(loadKeys(path))
    do {
        // The device's own report is the only reliable source of a DP's type, so read status first.
        let known = try await session.status(window: seconds("--seconds", default: ProbeDefaults.statusWindow))
        let knownType = known.first { $0.id == dp }?.type
        print(knownType.map { "dp \(dp) is reported as \($0)" } ?? "dp \(dp) not reported by the device; type inferred from the JSON value")
        let value = try TuyaBLEDPValue(json: json, type: knownType)
        let confirmed = try await session.set([TuyaBLEDataPoint(id: dp, value: value)])
        print("device confirmed:")
        printDataPoints(confirmed)
    } catch {
        await session.disconnect()
        fail("set failed: \(error)")
    }
    await session.disconnect()
default:
    fail(usage, code: 2)
}
exit(0)
