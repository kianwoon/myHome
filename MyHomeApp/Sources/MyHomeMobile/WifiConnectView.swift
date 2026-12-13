import SwiftUI

/// The sheet behind "Connect to Wi-Fi": the network name and password, a Send button and the result.
/// The password lives only in this view's state and is cleared as soon as it is handed over.
struct WifiConnectView: View {
    @ObservedObject var model: WifiConnectModel
    let dismiss: () -> Void
    @State private var ssid = ""
    @State private var password = ""
    /// Signal of the network picked from the scan; nil once the name is typed by hand.
    @State private var chosenSignal: WifiConnectSettings.Signal?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("wifi.ssid", text: $ssid)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: ssid) { _, name in chosenSignal = scannedSignal(of: name) }
                    SecureField("wifi.password", text: $password)
                    if chosenSignal == .weak {
                        Label("wifi.hint.weak", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                } footer: {
                    Text("wifi.hint.optional")
                }
                .disabled(model.isBusy)
                Section {
                    Button("wifi.scan") { model.scanNearby() }
                        .disabled(model.isBusy || model.isScanning)
                    scanView
                }
                Section {
                    Button("wifi.send") {
                        let name = ssid
                        let secret = password
                        password = ""
                        model.start(ssid: name, password: secret)
                    }
                    .disabled(ssid.isEmpty || model.isBusy || model.isScanning || model.phase == .connected)
                }
                Section { resultView }
            }
            .navigationTitle("wifi.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("accounts.done") { finish() }
                }
            }
        }
        .interactiveDismissDisabled(model.isBusy)
        .onDisappear { password = ""; model.cancel() }
    }

    /// The scan's outcome: the networks the device hears (tap one to fill the name field), or why not.
    @ViewBuilder private var scanView: some View {
        switch model.scan {
        case .idle:
            EmptyView()
        case .scanning:
            HStack { ProgressView(); Text("wifi.scan.scanning") }
        case .results(let networks):
            if networks.isEmpty {
                Text("wifi.scan.none").foregroundStyle(.secondary)
            } else {
                ForEach(Array(networks.enumerated()), id: \.offset) { _, network in
                    Button { ssid = network.ssid } label: {
                        HStack {
                            Text(network.ssid)
                            Spacer()
                            signalLabel(model.settings.signal(network.rssi))
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
        case .unsupported:
            Text("wifi.scan.unsupported").foregroundStyle(.secondary)
        case .failed(let code):
            VStack(alignment: .leading, spacing: 4) {
                Label("wifi.scan.failed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text(code).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// The signal of the scanned network with this exact name; nil when it was not in the scan.
    private func scannedSignal(of name: String) -> WifiConnectSettings.Signal? {
        guard case .results(let networks) = model.scan,
              let match = networks.first(where: { $0.ssid == name }) else { return nil }
        return model.settings.signal(match.rssi)
    }

    /// Bars and a word instead of a dBm number.
    @ViewBuilder private func signalLabel(_ signal: WifiConnectSettings.Signal?) -> some View {
        switch signal {
        case .strong: Label("wifi.signal.strong", systemImage: "wifi").foregroundStyle(.green)
        case .ok: Label("wifi.signal.ok", systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
        case .weak: Label("wifi.signal.weak", systemImage: "wifi.slash").foregroundStyle(.orange)
        case nil: Text("wifi.scan.signal.none").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var resultView: some View {
        switch model.phase {
        case .idle:
            Text("wifi.hint.24ghz").foregroundStyle(.secondary)
        case .sending:
            Label("wifi.sending", systemImage: "antenna.radiowaves.left.and.right")
        case .waiting:
            HStack { ProgressView(); Text("wifi.waiting") }
        case .connected:
            Label("wifi.connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .notConnected(let status):
            VStack(alignment: .leading, spacing: 4) {
                Label("wifi.notConnected", systemImage: "xmark.circle.fill").foregroundStyle(.orange)
                Text("wifi.stillBluetooth").font(.footnote)
                Text(chosenSignal == .weak ? "wifi.hint.weak" : "wifi.hint.24ghz").font(.footnote).foregroundStyle(.secondary)
                Text(statusText(status)).font(.caption2).foregroundStyle(.tertiary)
            }
        case .failed(let code):
            VStack(alignment: .leading, spacing: 4) {
                Label("wifi.failed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text(code).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func statusText(_ status: UInt8?) -> String {
        guard let status else { return String(localized: "wifi.status.none") }
        return String(format: String(localized: "wifi.status.format"), Int(status))
    }

    private func finish() {
        password = ""
        model.cancel()
        dismiss()
    }
}
