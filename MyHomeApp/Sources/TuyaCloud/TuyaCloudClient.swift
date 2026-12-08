import Foundation

/// Tuya mobile App API client (the Smart Life app's protocol), ported from
/// appapi.py. Dependency-free: Foundation, CryptoKit and URLSession only.
///
/// Credentials, the password hash and the session id never leave this type in
/// clear text: every failure is a `TuyaCloudError` carrying only a code, and
/// nothing is logged. The caller persists `sessionState()` (Keychain) and
/// hands it back through `restoreSession` on the next launch.
public actor TuyaCloudClient {
    let config: TuyaCloudConfig
    let credentials: TuyaCloudCredentials
    let builder: TuyaRequestBuilder
    let transport: TuyaHTTPTransport
    let clock: TuyaClock
    /// A fresh signed requestId per call (nil sends none: the appapi.py shape).
    let requestIdSource: @Sendable () -> String?

    var sid: String?
    var accessToken: String?
    var sidTime: TimeInterval = 0

    /// Throws a config error when the config or the account email is unusable.
    public init(config: TuyaCloudConfig, credentials: TuyaCloudCredentials,
                transport: TuyaHTTPTransport = TuyaURLSessionTransport(),
                clock: TuyaClock = TuyaSystemClock(),
                requestIdSource: @escaping @Sendable () -> String? = { UUID().uuidString.lowercased() }) throws {
        try config.validate()
        guard !credentials.email.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw TuyaCloudError.config("email")
        }
        self.config = config
        self.credentials = credentials
        self.builder = try TuyaRequestBuilder(config: config)
        self.transport = transport
        self.clock = clock
        self.requestIdSource = requestIdSource
    }

    // MARK: - Session state

    /// Session material for owner-only persistence; nil when there is none.
    public func sessionState() -> TuyaSessionState? {
        guard let sid = sid else { return nil }
        return TuyaSessionState(sid: sid, at: accessToken, savedAt: Int(sidTime))
    }

    /// Adopts a persisted session so a restart does not re-login.
    @discardableResult
    public func restoreSession(_ state: TuyaSessionState) -> Bool {
        restoreSession(sid: state.sid, at: state.at, savedAt: TimeInterval(state.savedAt))
    }

    /// Adopts a persisted session; a missing savedAt counts as "just now".
    @discardableResult
    public func restoreSession(sid: String, at: String? = nil, savedAt: TimeInterval? = nil) -> Bool {
        guard !sid.isEmpty else { return false }
        self.sid = sid
        accessToken = (at?.isEmpty == false) ? at : nil
        sidTime = savedAt ?? clock.now()
        return true
    }

    /// Drops the session (sign out).
    public func clearSession() {
        sid = nil
        accessToken = nil
        sidTime = 0
    }

    var hasPassword: Bool { !credentials.password.isEmpty }

    // MARK: - Transport

    /// One signed call: build, send, unwrap. `errorNumber` classifies a
    /// server-side failure (login calls use the token class).
    func api(_ call: TuyaCall, errorNumber: Int = TuyaErrorNumber.cloud) async throws -> TuyaJSON {
        let request = try builder.build(call, sid: sid, now: clock.now(),
                                        requestId: requestIdSource())
        let data = try await transport.send(request)
        let body: TuyaJSON
        do {
            body = try TuyaJSON.parse(data)
        } catch {
            throw TuyaCloudError(code: "BAD_JSON", number: TuyaErrorNumber.cloudResponse)
        }
        return try Self.unwrap(body, errorNumber: errorNumber)
    }

    /// The result on success; a code-only error otherwise.
    static func unwrap(_ body: TuyaJSON, errorNumber: Int) throws -> TuyaJSON {
        guard let object = body.objectValue, let success = object["success"] else {
            throw TuyaCloudError.badResponse()
        }
        if success.isTruthy { return object["result"] ?? .null }
        var code = "UNKNOWN"
        for key in ["errorCode", "code"] {
            if let value = object[key], value.isTruthy, let text = value.pythonString {
                code = text
                break
            }
        }
        if sessionErrorCodes.contains(code) { throw TuyaCloudError.session(code) }
        throw TuyaCloudError(code: code, number: errorNumber)
    }

    /// Server codes meaning the session id is gone or expired.
    static let sessionErrorCodes: Set<String> = [
        "USER_SESSION_INVALID", "USER_TOKEN_INVALID", "USER_SESSION_EXPIRED"
    ]

    /// Runs one call, retrying exactly once after a session expiry. A
    /// passwordless (email-code) session cannot be refreshed here, so its
    /// server code is surfaced instead.
    func withSessionRetry<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch let error as TuyaCloudError where error.isSession {
            guard hasPassword else { throw error }
            sid = nil
            try await login()
            return try await operation()
        }
    }

    /// One device action through the session retry helper.
    func deviceCall(_ call: TuyaCall) async throws -> TuyaJSON {
        try await withSessionRetry { try await api(call) }
    }
}
