import BriturnBLE
import SwiftUI
import TuyaBLE
import UIKit

/// Listens for the Tuya Bluetooth adverts of this moment and owns the list. Listen-only: it
/// never connects, pairs or writes, and it works without a Tuya sign-in.
@MainActor
final class NearbyBluetoothModel: ObservableObject {
    @Published private(set) var devices: [TuyaBLENearbyDevice] = []
    /// What the radio can do, when the transport can tell (polled while the screen is up).
    @Published private(set) var availability: TuyaBLEAvailability = .unknown
    private let scan = TuyaBLENearbyScan()
    private var pending: [TuyaBLENearbyDevice]?
    private var lastPublish = Date.distantPast
    private var flush: Task<Void, Never>?

    /// Runs until the calling task is cancelled (the screen going away), which stops the radio scan.
    /// With `settings` the list is published at most every `publishIntervalSeconds` (the last change
    /// always follows) and the radio state is polled on the same interval; without, every advert shows.
    func run(transport: TuyaBLETransport, settings: NearbyBluetoothSettings?) async {
        await scan.clear()
        devices = []
        let interval = settings?.publishIntervalSeconds
        var poller: Task<Void, Never>?
        if let reporter = transport as? TuyaBLEAvailabilityReporting, let interval {
            poller = Task { [weak self] in
                while !Task.isCancelled {
                    let state = await reporter.availability()
                    self?.availability = state
                    try? await Task.sleep(for: .seconds(interval))
                }
            }
        }
        defer { poller?.cancel(); flush?.cancel() }
        await scan.run(transport: transport) { [weak self] list in await self?.show(list, interval: interval) }
    }

    /// Leading edge when the list has been quiet for `interval`, otherwise one trailing publish.
    private func show(_ list: [TuyaBLENearbyDevice], interval: TimeInterval?) {
        guard let interval else { devices = list; return }
        pending = list
        let wait = interval - Date().timeIntervalSince(lastPublish)
        if wait <= 0 {
            publishPending()
        } else if flush == nil {
            flush = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.publishPending()
            }
        }
    }

    private func publishPending() {
        flush?.cancel()
        flush = nil
        guard let list = pending else { return }
        pending = nil
        devices = list
        lastPublish = Date()
    }
}

/// Diagnostic screen: every Tuya advert heard, including devices not on the account (for example
/// a fan in pairing mode), with decoded fields and raw bytes that can be copied or shared.
struct NearbyBluetoothView: View {
    @ObservedObject var context: HomeContext
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = NearbyBluetoothModel()
    @State private var expanded: Set<String> = []
    @State private var copied = false
    @State private var adding: AddTuyaDeviceModel?
    @State private var showAdd = false
    /// Briturn (LEDnetWF) lights heard that are not on the account, and the add sheet for one of them.
    @StateObject private var briturnNearby = BriturnNearbyModel()
    @State private var addingBriturn: AddBriturnDeviceModel?
    @State private var showAddBriturn = false
    /// Read-only ownership answers by device id, and the devices whose check is running.
    @State private var ownership: [String: TuyaBLEOwnershipCheck] = [:]
    @State private var checking: Set<String> = []

    private var pacing: NearbyBluetoothSettings? { context.settings?.nearbyBluetooth }

    /// Account device names by uuid, to tell a device that is already in the home from one that is not.
    private var knownNames: [String: String] {
        let rows = context.tuya?.allRows ?? []
        return Dictionary(rows.filter { !$0.device.uuid.isEmpty }.map { ($0.device.uuid, $0.device.name) },
                          uniquingKeysWith: { first, _ in first })
    }

    private var report: String {
        TuyaBLENearbyReport.diagnosticsText(devices: model.devices, knownNames: knownNames, ownership: ownership)
    }

    var body: some View {
        NavigationStack {
            content
                .glowForm()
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
                            scheduleCopiedReset()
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
        .onAppear { briturnNearby.bind(context.briturn) }
        .sheet(isPresented: $showAddBriturn, onDismiss: { addingBriturn = nil }) {
            if let addingBriturn {
                AddBriturnDeviceView(model: addingBriturn, signalSettings: context.settings?.wifiConnect,
                                     copiedResetSeconds: pacing?.copiedResetSeconds)
            }
        }
        .task {
            guard let route = context.tuyaBLE else { return }
            await model.run(transport: route.makeNearbyTransport(advertBufferLimit: pacing?.advertBufferLimit),
                            settings: pacing)
        }
        .onChange(of: model.devices) { _, devices in adding?.update(devices) }
        .sheet(isPresented: $showAdd, onDismiss: { adding = nil }) {
            if let adding { AddTuyaDeviceView(model: adding, copiedResetSeconds: pacing?.copiedResetSeconds) }
        }
    }

    /// Puts "Copied" back to the button's normal label after a moment.
    private func scheduleCopiedReset() {
        guard let seconds = pacing?.copiedResetSeconds else { return }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            copied = false
        }
    }

    /// The reason the radio cannot scan, when the transport said so.
    private var radioProblem: LocalizedStringKey? {
        switch model.availability {
        case .poweredOff: return "nearby.bluetoothOff"
        case .unauthorized: return "nearby.unauthorized"
        case .unsupported: return "nearby.unsupported"
        case .unknown, .ready: return nil
        }
    }

    /// This screen is for adding: a device already in the home is left out, unless its own advert
    /// says it was reset (then it can be added again).
    private var newDevices: [TuyaBLENearbyDevice] {
        model.devices.filter { device in
            guard let uuid = device.deviceUUID, knownNames[uuid] != nil else { return true }
            return isResetKnownDevice(device)
        }
    }

    @ViewBuilder private var content: some View {
        let devices = newDevices
        if !briturnNearby.lights.isEmpty {
            List {
                GlowSection("nearby.briturn.title") {
                    ForEach(briturnNearby.lights) { light in briturnRow(light) }
                }
                if !devices.isEmpty {
                    GlowSection { ForEach(devices) { device in row(device) } }
                }
            }
        } else if context.tuyaBLE == nil {
            ContentUnavailableView("nearby.unavailable", systemImage: "antenna.radiowaves.left.and.right.slash")
        } else if devices.isEmpty, let problem = radioProblem {
            ContentUnavailableView {
                Label("nearby.title", systemImage: "antenna.radiowaves.left.and.right.slash")
            } description: {
                Text(problem)
            }
        } else if devices.isEmpty {
            ContentUnavailableView {
                Label("nearby.title", systemImage: "antenna.radiowaves.left.and.right")
            } description: {
                Text("nearby.empty")
            }
        } else {
            List {
                GlowSection { ForEach(devices) { device in row(device) } }
            }
        }
    }

    /// A Briturn light heard nearby that is not on the account: "Add..." opens the add sheet.
    private func briturnRow(_ light: BLELight) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(light.name).font(.headline)
                Spacer()
                Text("nearby.rssi \(light.rssi)").foregroundStyle(.secondary)
            }
            Button("nearby.add") {
                addingBriturn = AddBriturnDeviceModel(light: light, briturn: context.briturn)
                showAddBriturn = addingBriturn != nil
            }
            .buttonStyle(.bordered)
        }
    }

    private func row(_ device: TuyaBLENearbyDevice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            rowDetails(device)
            if canOfferAdd(device) {
                Button(isResetKnownDevice(device) ? "nearby.addAgain" : "nearby.add") {
                    adding = AddTuyaDeviceModel(device: device, context: context)
                    showAdd = adding != nil
                }
                .buttonStyle(.bordered)
            }
            if canCheckOwnership(device) {
                Button("nearby.ownership") { checkOwnership(device) }
                    .buttonStyle(.bordered)
                    .disabled(checking.contains(device.id))
            }
            if let answer = ownership[device.id] {
                VStack(alignment: .leading, spacing: 2) {
                    ownershipLine("nearby.ownership.bind", answer.bindStatus)
                    ownershipLine("nearby.ownership.reset", answer.resetKey)
                }
                .font(.caption.monospaced())
                .textSelection(.enabled)
            }
        }
    }

    /// Any protocol 4 device with product bytes, in the home or not, with Tuya signed in and the
    /// activation configured: comparing an owned device with an unknown one is the point.
    private func canCheckOwnership(_ device: TuyaBLENearbyDevice) -> Bool {
        guard device.deviceUUID != nil, device.protocolVersion == TuyaBLEWire.protocolVersion4,
              device.productIDRaw?.isEmpty == false else { return false }
        return context.settings?.tuyaBLEActivation != nil && context.session.service != nil
    }

    /// Asks the cloud only (bind status, reset key); nothing is sent to the device.
    private func checkOwnership(_ device: TuyaBLENearbyDevice) {
        guard let uuid = device.deviceUUID, let product = device.productIDRaw,
              let service = context.session.service, let api = context.settings?.tuyaBLEActivation?.api else { return }
        checking.insert(device.id)
        Task {
            let cloud = TuyaActivationAdapter(service: service, api: api)
            ownership[device.id] = await TuyaBLEOwnershipCheck.run(cloud: cloud, uuid: uuid, productIDRaw: product)
            checking.remove(device.id)
        }
    }

    private func ownershipLine(_ label: LocalizedStringKey, _ answer: TuyaBLEOwnershipCheck.Answer) -> some View {
        HStack(spacing: 4) {
            Text(label)
            switch answer {
            case .bound: Text("nearby.ownership.bound")
            case .unbound: Text("nearby.ownership.unbound")
            case .granted: Text("nearby.ownership.granted")
            case .notConfigured: Text("nearby.ownership.notConfigured")
            case .refused(let reason): Text("nearby.ownership.refused \(reason)")
            }
        }
    }

    /// An unbound protocol 4 device, with Tuya signed in and the activation configured.
    /// A device not in the home, or one the home still lists whose own advert says it is unbound
    /// (factory reset: the cloud record is stale and it can no longer log in with the old keys).
    private func canOfferAdd(_ device: TuyaBLENearbyDevice) -> Bool {
        guard let uuid = device.deviceUUID, device.protocolVersion == TuyaBLEWire.protocolVersion4,
              knownNames[uuid] == nil || isResetKnownDevice(device) else { return false }
        return context.settings?.tuyaBLEActivation != nil && context.session.service != nil
    }

    private func isResetKnownDevice(_ device: TuyaBLENearbyDevice) -> Bool {
        guard let uuid = device.deviceUUID, knownNames[uuid] != nil else { return false }
        return device.advertBoundBit == false
    }

    private func rowDetails(_ device: TuyaBLENearbyDevice) -> some View {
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
                Label("nearby.inHome \(name)", systemImage: "checkmark.circle.fill")
            } else {
                Label("nearby.notAdded", systemImage: "plus.circle").foregroundStyle(.secondary)
            }
        } else {
            Label("nearby.unknown", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}
