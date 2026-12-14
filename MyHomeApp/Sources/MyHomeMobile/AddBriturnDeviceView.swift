import BriturnBLE
import BriturnCloud
import SwiftUI
import UIKit

/// Adds a new Briturn light, in steps the user starts one at a time: Check (read only), connect to
/// Wi-Fi and add, or add over Bluetooth only. The password lives only in this view's state and is
/// cleared as soon as it is handed over. The log (command ids, lengths, key names; no secrets) can be copied.
struct AddBriturnDeviceView: View {
    @StateObject private var model: AddBriturnDeviceModel
    /// Thresholds that turn a scan reading into Strong / OK / Weak; nil leaves the signal unlabelled.
    private let signalSettings: WifiConnectSettings?
    private let copiedResetSeconds: Double?
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var ssid = ""
    @State private var password = ""
    @State private var chosenBSSID: String?

    init(model: AddBriturnDeviceModel, signalSettings: WifiConnectSettings?, copiedResetSeconds: Double?) {
        _model = StateObject(wrappedValue: model)
        self.signalSettings = signalSettings
        self.copiedResetSeconds = copiedResetSeconds
    }

    var body: some View {
        NavigationStack {
            Form {
                GlowSection {
                    Text("addb.explain")
                    Text(model.light.name).font(.headline)
                }
                checkSection
                wifiSection
                bluetoothOnlySection
                if model.isRunning {
                    GlowSection {
                        HStack { ProgressView(); Text("addb.running") }
                        Button("addb.abort", role: .destructive) { model.abort() }
                    }
                }
                resultSection
            }
            .glowForm()
            .navigationTitle("addb.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("accounts.done") { finish() }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        UIPasteboard.general.string = model.logText
                        copied = true
                        scheduleCopiedReset()
                    } label: {
                        Label(copied ? "nearby.copied" : "add.copyLog", systemImage: "doc.on.doc")
                    }
                }
            }
        }
        .interactiveDismissDisabled(model.isRunning)
        .onDisappear { password = ""; model.abort() }
    }

    // MARK: - Step 1

    @ViewBuilder private var checkSection: some View {
        GlowSection("addb.step.check") {
            Button("addb.check") { model.check() }
                .disabled(model.isRunning || model.finished)
            if let report = model.report {
                if !report.lightAnswered {
                    Label("addb.check.unanswered", systemImage: "exclamationmark.triangle").foregroundStyle(Color.glow(.dangerText))
                }
                if report.alreadyInHome {
                    Label("addb.inHome", systemImage: "checkmark.circle")
                }
                Text(AddBriturnCheckText.lines(report).joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
        }
    }

    // MARK: - Step 2

    @ViewBuilder private var wifiSection: some View {
        GlowSection("addb.step.wifi") {
            GlassTextField("wifi.ssid", text: $ssid)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onChange(of: ssid) { _, name in chosenBSSID = scanned(name)?.bssid }
            GlassTextField("wifi.password", text: $password, secure: true)
            if let network = scanned(ssid), signal(of: network) == .weak {
                Label("wifi.hint.weak", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(Color.glow(.dangerText))
            }
            Text("wifi.hint.24ghz").font(.footnote).foregroundStyle(.secondary)
            Button("wifi.scan") { model.scanWifi() }
                .disabled(model.isRunning)
            scanView
            Button("addb.wifi.add") {
                let name = ssid
                let secret = password
                let bssid = chosenBSSID
                password = ""
                model.connectWifi(ssid: name, password: secret, bssid: bssid)
            }
            .disabled(ssid.isEmpty || model.isRunning || !model.canConnectWifi)
        }
    }

    @ViewBuilder private var scanView: some View {
        if let code = model.scanError {
            VStack(alignment: .leading, spacing: 4) {
                Label("wifi.scan.failed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.glow(.dangerText))
                Text(code).font(.footnote).foregroundStyle(.secondary)
            }
        } else if let networks = model.networks {
            if networks.isEmpty {
                Text("wifi.scan.none").foregroundStyle(.secondary)
            } else {
                ForEach(Array(networks.enumerated()), id: \.offset) { _, network in
                    Button { ssid = network.ssid } label: {
                        HStack {
                            Text(network.ssid)
                            Spacer()
                            signalLabel(signal(of: network))
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
    }

    private func scanned(_ name: String) -> BriturnWifiNetwork? {
        model.networks?.first { $0.ssid == name }
    }

    /// Strong / OK / Weak from the scan's `r` value, only when it reads as dBm (negative): the field's
    /// scale is unconfirmed, and a positive scale would label every network Strong.
    private func signal(of network: BriturnWifiNetwork) -> WifiConnectSettings.Signal? {
        guard let rssi = network.rssi, rssi < 0 else { return nil }
        return signalSettings?.signal(rssi)
    }

    @ViewBuilder private func signalLabel(_ signal: WifiConnectSettings.Signal?) -> some View {
        switch signal {
        case .strong: Label("wifi.signal.strong", systemImage: "wifi")
        case .ok: Label("wifi.signal.ok", systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
        case .weak: Label("wifi.signal.weak", systemImage: "wifi.slash").foregroundStyle(Color.glow(.dangerText))
        case nil: Text("wifi.scan.signal.none").foregroundStyle(.secondary)
        }
    }

    // MARK: - Step 3

    @ViewBuilder private var bluetoothOnlySection: some View {
        GlowSection {
            Button("addb.ble.add") { model.addBluetoothOnly() }
                .disabled(model.isRunning || !model.canAddBluetoothOnly)
            if model.report == nil {
                Text("addb.ble.needsCheck").font(.footnote).foregroundStyle(.secondary)
            } else if model.report?.supportsBluetoothOnly == false {
                Text("addb.ble.unsupported").font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("addb.step.ble")
        } footer: {
            Text("addb.ble.warning")
        }
    }

    // MARK: - Result

    @ViewBuilder private var resultSection: some View {
        switch model.result {
        case .none:
            EmptyView()
        case .added(let viaWifi):
            GlowSection { Label(viaWifi ? "addb.added.wifi" : "addb.added.ble", systemImage: "checkmark.circle.fill") }
        case .aborted:
            GlowSection { Text("addb.aborted") }
        case .failed(_, let failure):
            GlowSection {
                Label(failureTitle(failure), systemImage: "xmark.circle.fill").foregroundStyle(Color.glow(.dangerText))
                if let detail = failureDetail(failure) {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                if model.onAccount {
                    Label("addb.inHome", systemImage: "checkmark.circle")
                } else if model.wifiFailed {
                    Text(model.canAddBluetoothOnly ? "addb.fail.offerBle" : "addb.fail.offerCheck").font(.footnote)
                }
            }
        }
    }

    private func failureTitle(_ failure: BriturnAddFailure) -> LocalizedStringKey {
        switch failure {
        case .routerJoin: return "addb.fail.join"
        case .notOnline: return "addb.fail.notOnline"
        case .serverUnavailable: return "addb.fail.server"
        case .link: return "addb.fail.link"
        case .cloud: return "addb.fail.cloud"
        case .lightAlreadyInHome: return "addb.inHome"
        case .netTypeRejected: return "addb.fail.netType"
        case .needsPowerCycle: return "addb.fail.powerCycle"
        }
    }

    /// A code for the screen, never user data.
    private func failureDetail(_ failure: BriturnAddFailure) -> String? {
        switch failure {
        case .routerJoin(let state): return state.map { String(format: String(localized: "addb.joinState"), $0) }
        case .serverUnavailable(let reason), .link(let reason), .cloud(let reason): return reason
        case .netTypeRejected(let code): return String(code)
        case .needsPowerCycle(let seconds): return String(format: String(localized: "addb.poweredFor"), seconds / 60)
        case .notOnline, .lightAlreadyInHome: return nil
        }
    }

    private func finish() {
        password = ""
        model.abort()
        dismiss()
    }

    private func scheduleCopiedReset() {
        guard let seconds = copiedResetSeconds else { return }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            copied = false
        }
    }
}

/// The diagnostic lines of a Check report (English, like the Tuya sheet's: they are for copying).
enum AddBriturnCheckText {
    static func lines(_ report: BriturnCheckReport) -> [String] {
        var out: [String] = []
        if let advert = report.advert {
            out.append("MAC \(advert.macWithColons)")
            out.append("advert: sta \(advert.sta), mfr 0x\(String(advert.manufacturerID, radix: 16)), ble \(advert.bleVersion), product \(advert.productID), fw \(advert.firmwareVersion), led \(advert.ledVersion)")
        }
        if let state = report.netState {
            if let mac = state.mac { out.append("light MAC \(mac)") }
            out.append("version \(state.lverText ?? state.lver.map(String.init) ?? "-"), module \(state.moduleID ?? "-"), up \(state.secondsSincePowerOn.map { "\($0)s" } ?? "-")")
            out.append("net: LAN \(state.lanCode.map(String.init) ?? "-"), WAN \(state.wanCode.map(String.init) ?? "-")")
        }
        out.append("attribute types: \(report.attributeTypes)")
        out.append("supported commands: \(report.supportedCommands)")
        out.append("Bluetooth-only mode: \(report.supportsBluetoothOnly ? "supported (cmd 9 or 28)" : "not offered")")
        if let bind = report.bindState {
            out.append("cloud bind state: \(BriturnAddFlow.describe(bind))")
        } else if let error = report.bindError {
            out.append("cloud bind state: failed \(error)")
        }
        return out
    }
}
