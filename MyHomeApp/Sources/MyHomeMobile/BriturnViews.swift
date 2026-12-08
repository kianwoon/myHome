import BriturnCloud
import SwiftUI

/// The "Briturn lights" part of the home list. Shown whatever the Tuya side
/// is doing; its own errors stay in its own section.
struct BriturnSection: View {
    @ObservedObject var model: BriturnModel

    var body: some View {
        Section("Briturn lights") {
            switch model.phase {
            case .unavailable(let code):
                Text(code).foregroundStyle(.red)
            case .restoring:
                ProgressView()
            case .signedOut:
                NavigationLink("Sign in to Briturn") { BriturnSignInView(model: model) }
                if let code = model.errorCode { Text(code).foregroundStyle(.red) }
            case .signedIn(let maskedEmail):
                ForEach(model.rows) { row in BriturnRowView(model: model, row: row) }
                if model.rows.isEmpty && !model.loading {
                    Text("No Briturn lights found.").foregroundStyle(.secondary)
                }
                if let code = model.errorCode { Text(code).foregroundStyle(.red) }
                Button("Sign out of Briturn (\(maskedEmail))", role: .destructive) {
                    Task { await model.signOut() }
                }
            }
        }
        .task { await model.start() }
    }
}

struct BriturnRowView: View {
    @ObservedObject var model: BriturnModel
    let row: BriturnRow

    var body: some View {
        HStack {
            Text(row.device.name)
            Spacer()
            Image(systemName: row.device.online ? "circle.fill" : "circle")
                .foregroundStyle(row.device.online ? .green : .secondary)
                .accessibilityLabel(row.device.online ? "Online" : "Offline")
            if row.canSwitch {
                Toggle(row.device.name, isOn: binding)
                    .labelsHidden()
                    .disabled(model.busyID != nil || row.isOn == nil)
            }
        }
    }

    private var binding: Binding<Bool> {
        Binding(get: { row.isOn ?? false },
                set: { value in Task { await model.set(row, to: value) } })
    }
}

struct BriturnSignInView: View {
    @ObservedObject var model: BriturnModel
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var region: BriturnCloudRegion?

    var body: some View {
        Form {
            Section("Briturn account") {
                TextField("Email", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textContentType(.password)
                Picker("Region", selection: regionBinding) {
                    ForEach(BriturnCloudRegion.allCases) { region in
                        Text(region.title).tag(region)
                    }
                }
            }
            Section {
                Button("Sign in") {
                    Task { await model.signIn(email: email, password: password, region: regionBinding.wrappedValue) }
                }
                .disabled(email.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                if let code = model.errorCode { Text(code).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Briturn")
        .disabled(model.signingIn)
        .onChange(of: model.phase) { _, phase in
            if case .signedIn = phase {
                password = ""
                dismiss()
            }
        }
    }

    /// The picked region, else the configured default, else the first case.
    private var regionBinding: Binding<BriturnCloudRegion> {
        Binding(get: { region ?? model.defaultRegion ?? BriturnCloudRegion.allCases[0] },
                set: { region = $0 })
    }
}
