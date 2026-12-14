// Distinct display titles for dashboard cards. Many lights carry their room
// as their name, so identical names are told apart by group, then by a short
// suffix of the device id. Pure and generic: no device names or lengths here.

import Foundation

public enum DeviceTitles {
    public struct Title: Equatable {
        public let text: String
        /// True when the title is the device's group (the card then drops the group from its summary).
        public let fromGroup: Bool
    }

    static func key(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Uppercase alphanumerics of the id with any `prefix-` removed.
    static func idCore(_ id: String) -> String {
        let body = id.firstIndex(of: "-").map { String(id[id.index(after: $0)...]) } ?? id
        let core = String(body.filter { $0.isLetter || $0.isNumber }).uppercased()
        return core.isEmpty ? String(id.filter { $0.isLetter || $0.isNumber }).uppercased() : core
    }

    /// Shortest suffix of each member's id core that no other member shares.
    static func shortestSuffixes(_ members: [Device]) -> [String: String] {
        let cores = members.map { (id: $0.id, core: idCore($0.id)) }
        let longest = cores.map { $0.core.count }.max() ?? 0
        var result: [String: String] = [:]
        for entry in cores {
            var length = 1
            while length < entry.core.count {
                let suffix = String(entry.core.suffix(length))
                if !cores.contains(where: { $0.id != entry.id && $0.core.hasSuffix(suffix) }) { break }
                length += 1
            }
            result[entry.id] = String(entry.core.suffix(min(length, max(longest, 1))))
        }
        return result
    }

    /// Title per device id across the whole roster.
    public static func make(_ devices: [Device]) -> [String: Title] {
        var byName: [String: [Device]] = [:]
        var byGroup: [String: [Device]] = [:]
        for device in devices {
            byName[key(device.name), default: []].append(device)
            if let group = device.group, !key(group).isEmpty { byGroup[key(group), default: []].append(device) }
        }

        var titles: [String: Title] = [:]
        for (nameKey, sharing) in byName {
            if sharing.count == 1 { titles[sharing[0].id] = Title(text: sharing[0].name, fromGroup: false); continue }
            let suffixes = shortestSuffixes(sharing)
            for device in sharing {
                if let group = device.group?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !group.isEmpty, key(group) != nameKey {
                    let members = (byGroup[key(group)] ?? []).sorted { $0.id < $1.id }
                    var text = group
                    if members.count > 1, let index = members.firstIndex(where: { $0.id == device.id }) {
                        text += " · \(index + 1)"
                    }
                    titles[device.id] = Title(text: text, fromGroup: true)
                } else {
                    titles[device.id] = Title(text: "\(device.name) · \(suffixes[device.id] ?? "")", fromGroup: false)
                }
            }
        }

        // Rule 4: titles that still collide get the shortest unique id suffix.
        var byTitle: [String: [Device]] = [:]
        for device in devices { byTitle[key(titles[device.id]?.text ?? device.name), default: []].append(device) }
        for (_, colliding) in byTitle where colliding.count > 1 {
            let suffixes = shortestSuffixes(colliding)
            for device in colliding {
                guard let title = titles[device.id] else { continue }
                titles[device.id] = Title(text: "\(title.text) · \(suffixes[device.id] ?? "")", fromGroup: title.fromGroup)
            }
        }
        return titles
    }
}
