import SwiftUI
import TuyaBLE
import UIKit

/// Listens for the Tuya Bluetooth adverts of this moment and owns the list. Listen-only: it
/// never connects, pairs or writes, and it works without a Tuya sign-in.
@MainActor
final class NearbyBluetoothModel: ObservableObject {
    @Published private(set) var devices: [TuyaBLENearbyDevice] = []
    private let scan = TuyaBLENearbyScan()

    /// Runs until the calling task is cancelled (the screen going away), which stops the radio scan.
    func run(transport: TuyaBLETransport) async {
        await scan.clear()
        devices = []
        await scan.run(transport: transport) { [weak self] list in await self?.show(list) }
    }

    private func show(_ list: [TuyaBLENearbyDevice]) { devices = list }
}

/// Diagnostic screen: every Tuya advert heard, including devices not on the account (for example
/// a fan in pairing mode), with decoded fields and raw bytes that can be copied or shared.
struct NearbyBluetoothView: View {
    @ObservedObject var context: HomeContext
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = NearbyBluetoothModel()
    @State private var expanded: Set<String> = []
    @State private var copied = false

    /// Account device names by uuid, to tell a device that is already in the home from one that is not.
    private var knownNames: [String: String] {
        let rows = context.tuya?.allRows ?? []
        return Dictionary(rows.filter { !$0.device.uuid.isEmpty }.map { ($0.device.uuid, $0.device.name) },
                          uniquingKeysWith: { first, _ in first })
    }

    private var report: String {
        TuyaBLENearbyReport.diagnosticsText(devices: model.devices, knownNames: knownNames)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("nearby.title")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("accounts.done") { dismiss() }
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button {
                            UIPasteboard.general.string = report
                            copied = true
                        } label: {
                            Label(copied ? "nearby.copied" : "nearby.copy", systemImage: "doc.on.doc")
                        }
                        .disabled(model.devices.isEmpty)
                        Spacer()
                        ShareLink(item: report) { Label("nearby.share", systemImage: "square.and.arrow.up") }
                            .disabled(model.devices.isEmpty)
                    }
                }
        }
        .task {
            guard let route = context.tuyaBLE else { return }
            await model.run(transport: route.makeNearbyTransport())
        }
    }

    @ViewBuilder private var content: some View {
        if context.tuyaBLE == nil {
            ContentUnavailableView("nearby.unavailable", systemImage: "antenna.radiowaves.left.and.right.slash")
        } else if model.devices.isEmpty {
            ContentUnavailableView {
                Label("nearby.title", systemImage: "antenna.radiowaves.left.and.right")
            } description: {
                Text("nearby.empty")
            }
        } else {
            List(model.devices) { device in
                row(device)
            }
        }
    }

    private func row(_ device: TuyaBLENearbyDevice) -> some View {
        let isOpen = expanded.contains(device.id)
        return Button {
            if isOpen { expanded.remove(device.id) } else { expanded.insert(device.id) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    if let name = device.localName, !name.isEmpty { Text(name) } else { Text("nearby.unnamed") }
                    Spacer()
                    Text("nearby.rssi \(device.rssi)").foregroundStyle(.secondary)
                }
                .font(.headline)
                badge(device)
                HStack {
                    if let version = device.protocolVersion {
                        Text("nearby.protocol \(Int(version))")
                    } else {
                        Text("nearby.protocol.unknown")
                    }
                    Spacer()
                    Text(device.lastHeard, style: .relative)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if isOpen {
                    Text(TuyaBLENearbyReport.detailLines(device, knownNames: knownNames).joined(separator: "\n"))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func badge(_ device: TuyaBLENearbyDevice) -> some View {
        if let uuid = device.deviceUUID {
            if let name = knownNames[uuid] {
                Label("nearby.inHome \(name)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Label("nearby.notAdded", systemImage: "plus.circle").foregroundStyle(.orange)
            }
        } else {
            Label("nearby.unknown", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}
