// The device types of the sidebar's "Devices" section (HomeContent folds Briturn into Lights).
import SwiftUI
import MyHomeCore

enum DeviceGroup: String, CaseIterable, Identifiable {
    case fans, curtains, lights, plugs, climate, briturn, speakers, other

    /// General rule: any roster category listed here owns its own sidebar
    /// group, keyed on `device.category` rather than on DeviceKind. The
    /// kind-derived groups below must not claim those devices, so a source
    /// cannot double-appear. Categories NOT listed here keep the existing
    /// behaviour: classified by kind, falling through to Other.
    static let sourceCategories: Set<String> = ["briturn", KEFProtocol.category, CastProtocol.category]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fans: return "Fans"
        case .curtains: return "Curtains"
        case .lights: return "Lights"
        case .plugs: return "Plugs"
        case .climate: return "Climate"
        case .briturn: return "Briturn"
        case .speakers: return "Speakers"
        case .other: return "Other"
        }
    }

    var icon: String {
        switch self {
        case .fans: return "fanblades"
        case .curtains: return "curtains.closed"
        case .lights: return "lightbulb"
        case .plugs: return "powerplug"
        case .climate: return "thermometer.medium"
        case .briturn: return "lamp.desk"
        case .speakers: return DeviceKind.speaker.iconName
        case .other: return "square.grid.2x2"
        }
    }

    func contains(_ device: Device) -> Bool {
        let isSourceOwned = DeviceGroup.sourceCategories.contains(device.category.lowercased())
        switch self {
        case .fans: return !isSourceOwned && device.kind == .fan
        case .curtains: return !isSourceOwned && device.kind == .curtain
        case .lights: return !isSourceOwned && device.kind == .light
        case .plugs: return !isSourceOwned && device.kind == .plug
        case .climate: return !isSourceOwned && device.kind == .climate
        case .briturn: return device.category.lowercased() == "briturn"
        case .speakers: return device.category == KEFProtocol.category || device.category == CastProtocol.category
        case .other:
            return !isSourceOwned
                && ![DeviceKind.fan, .curtain, .light, .plug, .climate].contains(device.kind)
        }
    }
}
