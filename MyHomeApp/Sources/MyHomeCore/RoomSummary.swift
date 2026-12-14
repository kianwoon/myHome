import Foundation

/// The one-line device count shown on a room card ("4 lights · 2 fans · 1 plug").
public enum RoomSummary {
    /// Singular and plural noun per kind, in the order the summary lists them.
    private static let nouns: [(kind: DeviceKind, one: String, many: String)] = [
        (.light, "light", "lights"),
        (.fan, "fan", "fans"),
        (.plug, "plug", "plugs"),
        (.curtain, "curtain", "curtains"),
        (.purifier, "purifier", "purifiers"),
        (.climate, "climate sensor", "climate sensors"),
        (.speaker, "speaker", "speakers"),
        (.kettle, "kettle", "kettles"),
        (.unknown, "other device", "other devices")
    ]

    /// Every kind, in the order the summary lists them.
    public static var kindOrder: [DeviceKind] { nouns.map(\.kind) }

    /// Counts by kind, pluralised, joined with " · ". Empty input gives "No devices".
    public static func text(for kinds: [DeviceKind]) -> String {
        let parts = nouns.compactMap { noun -> String? in
            let count = kinds.filter { $0 == noun.kind }.count
            guard count > 0 else { return nil }
            return "\(count) \(count == 1 ? noun.one : noun.many)"
        }
        return parts.isEmpty ? "No devices" : parts.joined(separator: " · ")
    }

    public static func text(for devices: [Device]) -> String {
        text(for: devices.map(\.kind))
    }
}
