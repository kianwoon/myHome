import Foundation

/// One neighbour row: an address and the MAC (normalised) the kernel has for it.
public struct ARPEntry: Sendable, Equatable {
    public var ip: String
    public var mac: String

    public init(ip: String, mac: String) {
        self.ip = ip
        self.mac = mac
    }
}

/// What the ARP table says about one device (lan_recovery.resolve).
public enum ARPResolution: Sendable, Equatable {
    /// The MAC lives at exactly one other address: the device moved.
    case moved(String)
    /// Still at the current address, or the table is ambiguous: change nothing.
    case unchanged
    /// The table does not know the MAC: a sweep may help.
    case needsSweep
}

/// Parsing and lookup over `arp -an` output (lan_recovery.py parse_arp,
/// normalize_mac, addresses_for, resolve). Pure: no process, no socket.
public enum ARPTable {
    // swiftlint:disable:next force_try
    private static let line = try! NSRegularExpression(
        pattern: #"\((\d{1,3}(?:\.\d{1,3}){3})\)\s+at\s+([0-9A-Fa-f]{1,2}(?:[:-][0-9A-Fa-f]{1,2}){5})\b"#)

    /// `(ip, mac)` rows from `arp -an` text; incomplete rows are dropped.
    public static func parse(_ text: String) -> [ARPEntry] {
        var entries: [ARPEntry] = []
        for row in text.components(separatedBy: .newlines) {
            let range = NSRange(row.startIndex..., in: row)
            guard let match = line.firstMatch(in: row, range: range),
                  let ipRange = Range(match.range(at: 1), in: row),
                  let macRange = Range(match.range(at: 2), in: row),
                  let mac = normalizeMAC(String(row[macRange])) else { continue }
            entries.append(ARPEntry(ip: String(row[ipRange]), mac: mac))
        }
        return entries
    }

    /// Lowercase aa:bb:cc:dd:ee:ff, or nil. macOS prints rows without leading
    /// zeros ("0:1a:..."); the cloud sends them with; both go through here.
    public static func normalizeMAC(_ mac: String) -> String? {
        let text = mac.trimmingCharacters(in: .whitespaces).lowercased()
        let hex = CharacterSet(charactersIn: "0123456789abcdef")
        var parts: [String]
        if text.count == 12 && text.unicodeScalars.allSatisfy(hex.contains) {
            let characters = Array(text)
            parts = stride(from: 0, to: 12, by: 2).map { String(characters[$0..<($0 + 2)]) }
        } else {
            parts = text.components(separatedBy: CharacterSet(charactersIn: ":-."))
            if parts.count == 3 && parts.allSatisfy({ $0.count == 4 }) {
                parts = parts.flatMap { [String($0.prefix(2)), String($0.suffix(2))] }
            }
        }
        guard parts.count == 6 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard !part.isEmpty, let value = Int(part, radix: 16), value <= 0xff else { return nil }
            octets.append(value)
        }
        return octets.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    /// Every address listed for this MAC (deduplicated, in table order).
    public static func addresses(for mac: String, in entries: [ARPEntry]) -> [String] {
        guard let wanted = normalizeMAC(mac) else { return [] }
        var seen: [String] = []
        for entry in entries where entry.mac == wanted && !seen.contains(entry.ip) { seen.append(entry.ip) }
        return seen
    }

    /// MAC to address; when a MAC has several rows the first wins. For callers
    /// that only need "where is this MAC" (discovery refresh, roster seeding).
    public static func addressByMAC(_ entries: [ARPEntry]) -> [String: String] {
        var map: [String: String] = [:]
        for entry in entries where map[entry.mac] == nil { map[entry.mac] = entry.ip }
        return map
    }

    public static func resolve(mac: String, currentIP: String?, entries: [ARPEntry]) -> ARPResolution {
        let found = addresses(for: mac, in: entries)
        if found.isEmpty { return .needsSweep }
        if let currentIP = currentIP, found.contains(currentIP) { return .unchanged }
        return found.count == 1 ? .moved(found[0]) : .unchanged
    }
}
