import SwiftUI

/// What to say under an "Offline" device: when it was last seen (only where the app has a real
/// record, never guessed) and one plain line on what to check for the way it connects.
struct OfflineNoteView: View {
    /// How a device reaches the app, which decides the tip.
    enum Link: Hashable {
        case wifi
        case bluetooth

        var tip: LocalizedStringKey {
            switch self {
            case .wifi: return "offline.tip.wifi"
            case .bluetooth: return "offline.tip.bluetooth"
            }
        }
    }

    let lastSeen: Date?
    let links: [Link]
    /// Leading in a list, centre on the light page.
    var centered = false

    var body: some View {
        VStack(alignment: centered ? .center : .leading) {
            if let lastSeen {
                Text(String(localized: "offline.lastSeen \(lastSeen.formatted(.relative(presentation: .named)))"))
            }
            ForEach(links, id: \.self) { link in Text(link.tip) }
        }
        .font(.footnote)
        .foregroundStyle(.glassSubtext)
        .multilineTextAlignment(centered ? .center : .leading)
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
    }
}

/// The note for Briturn lights that cannot be reached: the time the app last got a reading (only
/// when exactly one light is named, so it is not ambiguous) and a tip by route, Bluetooth for a
/// light added in Bluetooth local mode, Wi-Fi for the others.
struct BriturnOfflineNote: View {
    @ObservedObject var model: BriturnModel
    /// The lights that cannot be reached.
    let rows: [BriturnRow]
    var centered = false

    var body: some View {
        if !rows.isEmpty {
            OfflineNoteView(lastSeen: rows.count == 1 ? model.lastSeen[rows[0].id] : nil, links: links, centered: centered)
        }
    }

    private var links: [OfflineNoteView.Link] {
        var result: [OfflineNoteView.Link] = []
        for row in rows {
            let link: OfflineNoteView.Link = row.device.isBluetoothOnly ? .bluetooth : .wifi
            if !result.contains(link) { result.append(link) }
        }
        return result
    }
}
