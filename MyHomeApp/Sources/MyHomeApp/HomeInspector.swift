// Details inspector of the native Mac window: one grouped Form for the
// selected row (a device or a light group). System colours and controls only;
// the look comes from HomeShared (HomeIconBadge, HomeRowState, one on/off rule).
import SwiftUI
import MyHomeCore
import KEFControl
import CastControl

extension EnvironmentValues {
    /// False while the window grows to open the details panel: the panel's loads wait for it, since
    /// each result redraws the window and would stall the slide (InspectorWindowGrowth `onSettled`).
    @Entry var panelSettled = true
}

struct HomeInspector: View {
    @EnvironmentObject private var store: DeviceStore
    @Environment(\.panelSettled) private var settled
    let entry: HomeEntry
    @State private var showingRename = false

    private var members: [Device] { entry.members }
    private var primary: Device? { members.first }
    private var isGroup: Bool { if case .lightGroup = entry { return true } else { return false } }
    private var isBriturn: Bool { primary?.category.lowercased() == DeviceGroup.briturnCategory }
    private var isSpeaker: Bool { primary.map { store.isKEF($0) || store.isCast($0) } ?? false }

    var body: some View {
        Form {
            Section {
                header
                if let device = plainTuya { TuyaTapResultLine(device: device) }
            }
            if let device = plainTuya { TuyaConnectionSection(device: device) }
            if isBriturn {
                InspectorLightSections(entry: entry)
            } else if let device = primary, isSpeaker {
                Section("Speaker") { speakerControls(device) }
                SpeakerManageSection(device: device)
            } else if let device = primary {
                InspectorTuyaSections(device: device)
                Section { ScheduleSection(device: device) }
            }
            Section("Device") { deviceRows }
            Section { footer }
        }
        .formStyle(.grouped)
        .task(id: settled ? entry.id : nil) { if settled { await loadStatus() } }
        .sheet(isPresented: $showingRename) {
            if let device = primary { RenameSheet(device: device) }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            HomeIconBadge(systemName: iconName, state: badgeState, diameter: 40,
                          kind: entry.isLight ? .light : primary?.kind)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.title(for: entry)).font(.headline).lineLimit(2)
                Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if hasPower {
                if let device = plainTuya {
                    // Control first (design section 5): a switch while live, Turn on / Turn off otherwise.
                    TuyaPowerControl(device: device, powerOnly: true)
                } else {
                    Toggle(store.title(for: entry), isOn: powerBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(store.isUnavailable(entry))
                }
            }
        }
    }

    /// The device when the panel shows a single plain Tuya device (not a light, speaker or group).
    private var plainTuya: Device? {
        guard !isGroup, !isBriturn, !isSpeaker, let device = primary, store.isPlainTuya(device) else { return nil }
        return device
    }

    private var iconName: String {
        isGroup ? DeviceKind.light.iconName : (primary?.kind.iconName ?? DeviceKind.unknown.iconName)
    }

    private var caption: String {
        let room = entry.room ?? "No room"
        switch entry {
        case .lightGroup(_, let lights):
            return "\(room) · Light group · \(lights.count) light\(lights.count == 1 ? "" : "s")"
        case .device(let device):
            return "\(room) · \(device.kind.label)"
        }
    }

    /// Lit lights show their own colour (warm white when in white mode).
    private var badgeState: HomeRowState {
        if store.isUnavailable(entry) { return .unavailable }
        guard store.isOn(entry) else { return .off }
        for light in members {
            guard let state = store.briturnStatus[light.id], state.on else { continue }
            if state.r > 0 || state.g > 0 || state.b > 0 {
                return .lit(Color(red: Double(state.r) / 255, green: Double(state.g) / 255, blue: Double(state.b) / 255))
            }
            return .lit(BriturnWhitePlate.color(at: 0))
        }
        return .on
    }

    /// Speakers switch inside their own controls and covers have no power state.
    private var hasPower: Bool {
        guard let device = primary, !isSpeaker else { return false }
        if isBriturn { return true }
        // A plain Tuya device keeps its control even before any value was read (it then shows Turn on / Turn off).
        if store.isPlainTuya(device) { return store.tuyaHasPower(device) }
        return store.state(for: device).power != nil && device.kind != .curtain
    }

    private var powerBinding: Binding<Bool> {
        Binding(
            get: { store.isOn(entry) },
            set: { newValue in
                Task {
                    switch entry {
                    case .lightGroup(let name, _): await store.dashboardGroupPower(name, to: newValue)
                    case .device(let device): await store.dashboardPower(device, to: newValue)
                    }
                }
            }
        )
    }

    @ViewBuilder
    private func speakerControls(_ device: Device) -> some View {
        if store.isKEF(device) {
            KEFControls(device: device)
        } else {
            CastControls(device: device)
        }
    }

    // MARK: Device section

    @ViewBuilder
    private var deviceRows: some View {
        Picker("Room", selection: roomBinding) {
            Text(entry.room == nil && isGroup ? "Choose room…" : "None").tag(String?.none)
            ForEach(roomOptions, id: \.self) { name in
                Text(name).tag(String?.some(name))
            }
        }
        LabeledContent("Name") {
            HStack(spacing: 8) {
                Text(store.title(for: entry)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                // Group names come from the Briturn cloud; only a single device renames here.
                // Speakers rename in their own details section (a local record, not the Tuya cloud).
                if !isGroup, primary != nil, !isSpeaker {
                    Button("Rename…") { showingRename = true }.controlSize(.small)
                }
            }
        }
    }

    /// Rooms in use anywhere (Tuya devices and light groups), plus this row's own.
    private var roomOptions: [String] {
        let names = store.roomOptions
        guard let own = entry.room, !names.contains(own) else { return names }
        return (names + [own]).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var roomBinding: Binding<String?> {
        Binding(
            get: { entry.room },
            set: { newRoom in
                // KEF and Cast speakers keep their room in MyHome's own record, not in the Tuya roster.
                if let device = primary, isSpeaker {
                    if store.isKEF(device) {
                        store.updateKEFSpeaker(id: device.id, room: newRoom ?? "")
                    } else {
                        store.updateCastSpeaker(id: device.id, room: newRoom ?? "")
                    }
                    return
                }
                let lights = members
                Task { await store.setRoom(members: lights, room: newRoom) }
            }
        )
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(transportText).font(.caption).foregroundStyle(.secondary)
            ForEach(errors, id: \.self) { message in
                Text(message).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var errors: [String] {
        var seen: [String] = []
        for message in members.compactMap({ store.statusErrors[$0.id] }) + [store.errorText].compactMap({ $0 })
        where !seen.contains(message) {
            seen.append(message)
        }
        return seen
    }

    private var transportText: String {
        switch entry {
        case .device(let device): return store.transportLine(for: device)
        case .lightGroup(_, let lights):
            return "\(lights.count) lights · " + store.transportSummary(for: lights)
        }
    }

    private func loadStatus() async {
        for device in members {
            if device.category.lowercased() == DeviceGroup.briturnCategory {
                await store.loadBriturnStatus(for: device)
            } else if !store.isKEF(device), !store.isCast(device) {
                await store.loadStatus(for: device)
            }
        }
    }
}

extension DeviceStore {
    /// Every transport a device answers on, same wording as the old detail view.
    func transportLine(for device: Device) -> String {
        var lines: [String] = []
        if device.hasAddress { lines.append("WiFi: \(device.ip)") }
        if isBLELive(for: device) {
            lines.append("Bluetooth: in range")
        } else if isBLEAvailable(for: device) {
            lines.append("Bluetooth: seen before, not in range now")
        }
        if isBriturnCloudAvailable(for: device) { lines.append("Briturn Cloud: connected") }
        if lines.isEmpty {
            lines.append(device.isBLE ? "Bluetooth: waiting for advertisement…" : "No transport")
        }
        return lines.joined(separator: "  ·  ")
    }

    /// One short word for the best transport of a light ("Wi-Fi", "Bluetooth", "Cloud").
    func transportWord(for device: Device) -> String {
        if device.hasAddress { return "Wi-Fi" }
        if isBLELive(for: device) || isBLEAvailable(for: device) { return "Bluetooth" }
        if isBriturnCloudAvailable(for: device) { return "Cloud" }
        return "No transport"
    }

    func transportSummary(for devices: [Device]) -> String {
        let words = Set(devices.map { transportWord(for: $0) }).sorted()
        return words.joined(separator: ", ")
    }
}
