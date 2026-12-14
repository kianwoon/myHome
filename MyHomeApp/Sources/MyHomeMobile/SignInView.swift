import SwiftUI

/// Tuya / Smart Life sign-in, pushed from the accounts screen (the nav bar's
/// back button is the way out). Leaves itself once the session is signed in.
struct SignInView: View {
    @ObservedObject var session: SessionModel
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var country = ""
    @State private var code = ""

    var body: some View {
        Form {
            GlowSection {
                Text("tuya.signin.explain").foregroundStyle(.secondary)
            }
            GlowSection("tuya.signin.account") {
                GlassTextField("common.email", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                GlassTextField("tuya.signin.country", text: $country)
                    .keyboardType(.numberPad)
            }
            if session.codeSent {
                codeSection
            } else {
                passwordSection
            }
            if let errorCode = session.errorCode {
                GlowSection { Text(errorCode).foregroundStyle(Color.glow(.dangerText)) }
            }
        }
        .glowForm()
        .navigationTitle("tuya.signin.title")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(session.busy)
        .onAppear {
            if email.isEmpty { email = session.knownEmail }
            if country.isEmpty { country = session.knownCountry }
        }
        .onDisappear { session.cancelCode() }
        .onChange(of: isSignedIn) { _, signedIn in
            if signedIn {
                password = ""
                dismiss()
            }
        }
    }

    private var isSignedIn: Bool {
        if case .signedIn = session.phase { return true }
        return false
    }

    private var passwordSection: some View {
        GlowSection {
            GlassTextField("common.password", text: $password, secure: true)
                .textContentType(.password)
            Button("common.signIn") {
                Task { await session.signIn(email: email, password: password, country: country) }
            }
            .disabled(email.trimmed.isEmpty || password.isEmpty)
            Button("tuya.signin.emailCode") {
                Task { await session.requestCode(email: email, country: country) }
            }
            .disabled(email.trimmed.isEmpty)
        }
    }

    private var codeSection: some View {
        GlowSection("tuya.signin.codeHeader") {
            GlassTextField("tuya.signin.code", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
            Button("tuya.signin.verify") {
                Task { await session.signIn(code: code) }
            }
            .disabled(code.trimmed.isEmpty)
            Button("tuya.signin.back", role: .cancel) { session.cancelCode() }
        }
    }
}
