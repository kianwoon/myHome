import Foundation
import TuyaCloud

/// App-level auth state: config check, Keychain restore, sign-in, sign-out.
/// Email, password, country code and the session live in the Keychain only.
@MainActor
final class SessionModel: ObservableObject {
    enum Phase {
        case configProblem(AppConfig.Failure)
        case restoring
        case signedOut
        case signedIn
    }

    static let credentialsKey = "credentials"
    static let sessionKey = "session"

    @Published private(set) var phase: Phase = .restoring
    @Published private(set) var errorCode: String?
    @Published private(set) var codeSent = false
    @Published private(set) var busy = false
    /// Prefill for the sign-in form (never the password).
    @Published private(set) var knownEmail = ""
    @Published private(set) var knownCountry = ""

    /// Runs on the user's explicit sign-out only (not on expiry or relaunch).
    var onSignOut: (() -> Void)?
    private(set) var service: CloudService?
    private var config: TuyaCloudConfig?
    private(set) var settings: AppSettings?
    private var pending: (credentials: TuyaCloudCredentials, service: CloudService)?
    private let store: SecretStore
    private let factory: CloudServiceFactory

    init(configResult: Result<AppConfig.Loaded, AppConfig.Failure>, store: SecretStore,
         factory: @escaping CloudServiceFactory) {
        self.store = store
        self.factory = factory
        switch configResult {
        case .success(let loaded):
            self.config = loaded.cloud
            self.settings = loaded.settings
        case .failure(let failure): phase = .configProblem(failure)
        }
    }

    // MARK: - Launch

    /// Adopts the Keychain session when there is one; otherwise sign-in.
    func restore() async {
        guard let config = config else { return }
        guard let credentials = loadCredentials() else {
            phase = .signedOut
            return
        }
        knownEmail = credentials.email
        knownCountry = credentials.countryCode
        guard let data = store.read(Self.sessionKey),
              let state = try? JSONDecoder().decode(TuyaSessionState.self, from: data),
              let restored = try? factory(config, credentials),
              await restored.restoreSession(state) else {
            phase = .signedOut
            return
        }
        service = restored
        phase = .signedIn
    }

    // MARK: - Sign in

    func signIn(email: String, password: String, country: String) async {
        let credentials = TuyaCloudCredentials(email: email.trimmed, password: password, countryCode: country.trimmed)
        await authenticate(credentials) { try await $0.login() }
    }

    /// Asks Tuya to email a one-time code; the code form then appears.
    func requestCode(email: String, country: String) async {
        guard let config = config else { return }
        let credentials = TuyaCloudCredentials(email: email.trimmed, password: "", countryCode: country.trimmed)
        await run {
            let candidate = try self.factory(config, credentials)
            try await candidate.sendEmailCode()
            self.pending = (credentials, candidate)
            self.codeSent = true
        }
    }

    func signIn(code: String) async {
        guard let pending = pending else { return }
        await run {
            try await pending.service.login(withCode: code.trimmed)
            await self.adopt(pending.service, credentials: pending.credentials)
        }
    }

    func cancelCode() {
        pending = nil
        codeSent = false
        errorCode = nil
    }

    private func authenticate(_ credentials: TuyaCloudCredentials,
                              _ login: @escaping (CloudService) async throws -> Void) async {
        guard let config = config else { return }
        await run {
            let candidate = try self.factory(config, credentials)
            try await login(candidate)
            await self.adopt(candidate, credentials: credentials)
        }
    }

    private func run(_ work: () async throws -> Void) async {
        busy = true
        errorCode = nil
        do { try await work() } catch { errorCode = ErrorText.code(error) }
        busy = false
    }

    private func adopt(_ adopted: CloudService, credentials: TuyaCloudCredentials) async {
        if let data = try? JSONEncoder().encode(credentials) { store.write(data, for: Self.credentialsKey) }
        service = adopted
        pending = nil
        codeSent = false
        knownEmail = credentials.email
        knownCountry = credentials.countryCode
        await persistSession()
        phase = .signedIn
    }

    // MARK: - Session upkeep

    /// Saves the (possibly refreshed) session after calls.
    func persistSession() async {
        guard let state = await service?.sessionState(),
              let data = try? JSONEncoder().encode(state) else { return }
        store.write(data, for: Self.sessionKey)
    }

    /// A call failed with a session error: drop the session, back to sign-in.
    func sessionExpired() {
        store.remove(Self.sessionKey)
        service = nil
        phase = .signedOut
    }

    func signOut() {
        onSignOut?()
        store.remove(Self.sessionKey)
        store.remove(Self.credentialsKey)
        service = nil
        pending = nil
        codeSent = false
        errorCode = nil
        knownEmail = ""
        knownCountry = ""
        phase = .signedOut
    }

    private func loadCredentials() -> TuyaCloudCredentials? {
        guard let data = store.read(Self.credentialsKey) else { return nil }
        return try? JSONDecoder().decode(TuyaCloudCredentials.self, from: data)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
