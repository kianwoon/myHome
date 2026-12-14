import SwiftUI
import MyHomeCore

/// Renames a device through the bridge rename command (cloud PUT first) and
/// lets the store re-list the confirmed roster instead of editing the local
/// model directly.
struct RenameSheet: View {
    @EnvironmentObject private var store: DeviceStore
    @Environment(\.dismiss) private var dismiss
    let device: Device
    @State private var name: String
    @State private var saving = false

    init(device: Device) {
        self.device = device
        _name = State(initialValue: device.name)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isValid: Bool { !trimmed.isEmpty && trimmed.count <= 50 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename Device")
                .font(.headline)
            Text("Updates the name in Tuya Cloud, then re-syncs this roster.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .onSubmit(submit)
            HStack {
                if let error = store.errorText {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(saving ? "Renaming…" : "Rename", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid || saving)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func submit() {
        guard isValid, !saving else { return }
        saving = true
        Task {
            let ok = await store.rename(device, to: trimmed)
            saving = false
            if ok { dismiss() }
        }
    }
}
