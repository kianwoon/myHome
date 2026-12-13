import SwiftUI

/// The sheet behind "Connect to Wi-Fi": the network name and password, a Send button and the result.
/// The password lives only in this view's state and is cleared as soon as it is handed over.
struct WifiConnectView: View {
    @ObservedObject var model: WifiConnectModel
    let dismiss: () -> Void
    @State private var ssid = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("wifi.ssid", text: $ssid)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("wifi.password", text: $password)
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
                            Text(signalText(network.rssi)).foregroundStyle(.secondary)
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

    private func signalText(_ rssi: Int?) -> String {
        guard let rssi else { return String(localized: "wifi.scan.signal.none") }
        return String(format: String(localized: "wifi.scan.signal.format"), rssi)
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
                Label("wifi.notConnected", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                Text(statusText(status)).font(.footnote).foregroundStyle(.secondary)
                Text("wifi.hint.24ghz").font(.footnote).foregroundStyle(.secondary)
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
