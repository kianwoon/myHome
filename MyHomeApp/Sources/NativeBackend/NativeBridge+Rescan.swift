import Foundation
import TuyaCloud
import TuyaLocal

/// rescan: reconcile the roster with the cloud and the LAN
/// (bridge.py handle_rescan :777). The roster converges to the UNION of the
/// cloud roster and the LAN scan; a cloud failure degrades to LAN-only, and the
/// reply's `cloud` flag says which paths ran.
extension NativeBridge {
    func handleRescan(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        let window = config.bridge.rescanWindow.clamp(request["window"]?.pythonInt.map(Double.init))

        // Cloud identities first, so a device only the cloud reports is added and
        // a device seen on both gets its LAN address merged onto the cloud entry.
        var cloudOK = false
        var cloudAdded = 0
        var source: String?
        if let (devices, listedBy) = await rescanRoster(),
           let counts = try? mergeCloudRoster(devices, prune: false) {
            cloudOK = true
            cloudAdded = counts.added
            source = listedBy
        }

        // byID: the merge matches roster entries by device id.
        var discovery = config.backend.discovery
        discovery.windowSeconds = window
        var found: [String: TuyaDiscoveredDevice] = [:]
        for device in await deps.scanner.scan(config: discovery) { found[device.id] = device }

        // Devices the broadcast missed are re-located by MAC (ARP table).
        let arp = await arpEntries(skipping: Set(found.keys))
        var merged = 0
        do {
            try roster.update { fresh in
                for index in fresh.indices {
                    guard case .object(var object) = fresh[index], let id = object["id"]?.stringValue else { continue }
                    var changed = false
                    if let device = found[id] {
                        if !device.ip.isEmpty, object["ip"]?.stringValue != device.ip {
                            object["ip"] = .string(device.ip)
                            changed = true
                        }
                        if let version = device.version, !version.isEmpty, object["version"]?.stringValue != version {
                            object["version"] = .string(version)
                            changed = true
                        }
                    } else if let table = arp, let moved = Self.refreshedAddress(RosterEntry(object), table) {
                        object["ip"] = .string(moved)
                        changed = true
                    }
                    if changed {
                        fresh[index] = .object(object)
                        merged += 1
                    }
                }
            }
        } catch {
            return writeFailure(error)
        }
        var pairs: [(String, TuyaJSON)] = [
            ("merged", .int(merged)), ("cloud", .bool(cloudOK)),
            ("source", .string(source ?? Self.noSource)), ("added", .int(cloudAdded))
        ]
        if appAPI.needsSignIn { pairs.append(("appapi", .string(texts(.signinRequired)))) }
        return Reply.ok(pairs)
    }

    /// The `source` of a rescan no cloud path answered.
    static let noSource = "none"

    /// The cloud roster a rescan merges, and the path that listed it (bridge.py
    /// handle_rescan). With an App API account the app roster is primary and IoT
    /// Core is the last resort, tried only when the account has a live session;
    /// without one IoT Core is asked directly (the App API has nothing to add).
    /// A failure or an empty roster means LAN-only.
    private func rescanRoster() async -> ([CloudRosterDevice], String)? {
        if appAPI.isConfigured {
            if let listed = await appRoster() { return (listed, Self.appAPISource) }
            guard appAPI.isSessionReady else { return nil }
        }
        guard let client = iot.client(), case .value(let listed) = await iotRoster(client), !listed.isEmpty else {
            return nil
        }
        return (listed, Self.iotSource)
    }

    /// The ARP table for a post-scan refresh, after one sweep when a device the
    /// scan missed has a MAC the table does not know (once per cooldown). Nil when
    /// the table is unreadable: a sweep cannot fix that, so nothing changes.
    private func arpEntries(skipping skip: Set<String>) async -> [ARPEntry]? {
        var table = await deps.arp.readARP()
        guard !table.isEmpty else { return nil }
        let devices = entries()
        let missing = devices.contains { device in
            guard let id = device.id, !skip.contains(id), let mac = device.mac else { return false }
            return ARPTable.addresses(for: mac, in: table).isEmpty
        }
        if missing, let target = devices.compactMap(\.ip).first, await recovery.startSweep(near: target) {
            await recovery.waitForSweep()
            table = await deps.arp.readARP()
        }
        return table
    }

    /// Where the ARP table now places a device: its one other address when it
    /// moved, or its single address when it had none (lan_recovery.refresh_roster).
    static func refreshedAddress(_ entry: RosterEntry, _ table: [ARPEntry]) -> String? {
        guard let mac = entry.mac else { return nil }
        if case .moved(let address) = ARPTable.resolve(mac: mac, currentIP: entry.ip, entries: table) {
            return address
        }
        return nil
    }
}
