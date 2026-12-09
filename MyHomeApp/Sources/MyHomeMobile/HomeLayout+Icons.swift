import Foundation

/// SF Symbol choice. It reads only structured data: the device's category
/// code, then its product-spec dp codes. A name is never consulted.
extension HomeLayout {
    func icon(for row: DeviceRow) -> String {
        if let symbol = categoryIcons[row.device.category] { return symbol }
        let codes = (row.spec?.spec.values.map(\.code) ?? []).sorted()
        for code in codes {
            if let symbol = specCodeIcons[code] { return symbol }
        }
        return genericDeviceIcon
    }

    func icon(for item: HomeItem) -> String {
        switch item {
        case .device(let row): return icon(for: row)
        case .lights: return lightGroupIcon
        case .speaker, .cast: return speakerSymbol
        }
    }

    /// The configured speaker symbol, else the generic device one.
    var speakerSymbol: String { speakerIcon ?? genericDeviceIcon }

    /// The most common icon among the room's items (ties: alphabetical), or
    /// the generic room symbol for an empty room.
    func icon(for room: HomeRoom) -> String {
        let counts = room.items.reduce(into: [String: Int]()) { $0[icon(for: $1), default: 0] += 1 }
        let best = counts.max { lhs, rhs in
            lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key > rhs.key
        }
        return best?.key ?? roomIcon
    }
}
