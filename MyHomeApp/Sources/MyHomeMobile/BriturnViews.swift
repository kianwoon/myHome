import BriturnCloud
import SwiftUI

struct BriturnSignInView: View {
    @ObservedObject var model: BriturnModel
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var region: BriturnCloudRegion?

    var body: some View {
        Form {
            GlowSection {
                Text("briturn.signin.explain").foregroundStyle(.secondary)
            }
            GlowSection("briturn.signin.account") {
                GlassTextField("common.email", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                GlassTextField("common.password", text: $password, secure: true)
                    .textContentType(.password)
                Picker("common.region", selection: regionBinding) {
                    ForEach(BriturnCloudRegion.allCases) { region in
                        Text(region.title).tag(region)
                    }
                }
            }
            GlowSection {
                Button("common.signIn") {
                    Task { await model.signIn(email: email, password: password, region: regionBinding.wrappedValue) }
                }
                .disabled(email.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                if let code = model.errorCode { Text(code).foregroundStyle(Color.glow(.dangerText)) }
            }
        }
        .glowForm()
        .navigationTitle("briturn.signin.title")
        .navigationBarTitleDisplayMode(.inline)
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
