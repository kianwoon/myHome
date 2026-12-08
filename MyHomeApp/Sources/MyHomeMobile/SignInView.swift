import SwiftUI

struct SignInView: View {
    @ObservedObject var session: SessionModel
    @State private var email = ""
    @State private var password = ""
    @State private var country = ""
    @State private var code = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    TextField("Email", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Country code", text: $country)
                        .keyboardType(.numberPad)
                }
                if session.codeSent {
                    codeSection
                } else {
                    passwordSection
                }
                if let errorCode = session.errorCode {
                    Section { Text(errorCode).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Sign in")
            .disabled(session.busy)
            .onAppear {
                if email.isEmpty { email = session.knownEmail }
                if country.isEmpty { country = session.knownCountry }
            }
        }
    }

    private var passwordSection: some View {
        Section {
            SecureField("Password", text: $password)
                .textContentType(.password)
            Button("Sign in") {
                Task { await session.signIn(email: email, password: password, country: country) }
            }
            .disabled(email.trimmed.isEmpty || password.isEmpty)
            Button("Email me a code") {
                Task { await session.requestCode(email: email, country: country) }
            }
            .disabled(email.trimmed.isEmpty)
        }
    }

    private var codeSection: some View {
        Section("Code from your email") {
            TextField("Code", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
            Button("Verify") {
                Task { await session.signIn(code: code) }
            }
            .disabled(code.trimmed.isEmpty)
            Button("Back", role: .cancel) { session.cancelCode() }
        }
    }
}
