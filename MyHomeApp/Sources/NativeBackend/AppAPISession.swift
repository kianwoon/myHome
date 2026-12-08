import Foundation
import TuyaCloud

/// A JSON file the bridge owns beside devices.json (tinytuya.json,
/// appapi-session.json): read leniently, replaced atomically, owner-only.
final class JSONFile: @unchecked Sendable {
    let url: URL
    private let tempPrefix: String
    private let tempSuffix: String

    init(url: URL, tempPrefix: String, tempSuffix: String = "") {
        self.url = url
        self.tempPrefix = tempPrefix
        self.tempSuffix = tempSuffix
    }

    /// The top-level object, or an empty one when the file is absent, unreadable or not an object.
    func read() -> TuyaJSONObject {
        PathLocks.shared.withLock(path: url.path) {
            guard let data = FileManager.default.contents(atPath: url.path),
                  let object = (try? TuyaJSON.parse(data))?.objectValue else { return TuyaJSONObject() }
            return object
        }
    }

    /// Replaces the file; `indentUnit` nil writes compact JSON.
    func write(_ object: TuyaJSONObject, indentUnit: String? = nil) throws {
        try PathLocks.shared.withLock(path: url.path) {
            let value = TuyaJSON.object(object)
            let text = indentUnit.map { RosterJSON.pretty(value, indentUnit: $0) } ?? value.compactString()
            try AtomicFile.write(text, to: url, tempPrefix: tempPrefix, tempSuffix: tempSuffix)
        }
    }
}

/// The App API account: identity resolution, the client, and the persisted
/// session (bridge.py _appapi_identity, make_appapi, appapi_configured,
/// appapi_session_ready). The session file is the Python bridge's own
/// `appapi-session.json` -- {email, countryCode, sid, at, savedAt} -- so the
/// user is not asked for a new email code after the move to the native backend.
final class AppAPISession: @unchecked Sendable {
    struct Identity: Equatable {
        var email: String?
        var country: String
    }

    private struct ClientKey: Equatable {
        let identity: Identity
        let password: String
        let cloud: TuyaCloudConfig
    }

    let credentials: JSONFile
    let session: JSONFile
    private let config: NativeBridgeConfig
    private let factory: CloudAccountFactory
    private let lock = NSLock()
    private var cached: (key: ClientKey, account: CloudAccount)?

    init(credentials: JSONFile, session: JSONFile, config: NativeBridgeConfig, factory: @escaping CloudAccountFactory) {
        self.credentials = credentials
        self.session = session
        self.config = config
        self.factory = factory
    }

    // MARK: - Identity

    /// Email and country for sign-in: request, then tinytuya.json, then the saved session.
    func identity(_ request: TuyaJSONObject? = nil) -> Identity {
        let stored = credentials.read()
        let saved = session.read()
        var email = request?.string("email")
        if email?.trimmingCharacters(in: .whitespaces).isEmpty != false {
            email = Self.truthyString(stored["appApiEmail"]) ?? Self.truthyString(saved["email"])
        }
        email = email?.trimmingCharacters(in: .whitespaces)
        var country = Self.present(request?["countryCode"])
        if country == nil { country = Self.present(stored["appApiCountryCode"]) }
        if country == nil { country = Self.present(saved["countryCode"]) }
        return Identity(email: (email?.isEmpty ?? true) ? nil : email, country: country ?? "")
    }

    /// A non-empty appApiEmail is all it takes (the password is optional).
    var isConfigured: Bool { identity().email != nil }

    /// A saved session exists for the configured account.
    var isSessionReady: Bool {
        let saved = session.read()
        guard let sid = saved.string("sid"), !sid.isEmpty else { return false }
        return saved.string("email") == identity().email
    }

    /// `signin_required` applies: an account is set up but has no session.
    var needsSignIn: Bool { isConfigured && !isSessionReady }

    // MARK: - Client

    /// The client for the account, with its saved session restored; nil when no
    /// email is configured. One client is kept per account so a session it
    /// refreshed survives between commands.
    func account(email: String? = nil, country: String? = nil, request: TuyaJSONObject? = nil) async -> CloudAccount? {
        var identity = self.identity(request)
        if let email = email?.trimmingCharacters(in: .whitespaces), !email.isEmpty {
            identity = Identity(email: email, country: country ?? identity.country)
        }
        guard let address = identity.email else { return nil }
        let stored = credentials.read()
        let password = Self.truthyString(stored["appApiPassword"])?.trimmingCharacters(in: .whitespaces) ?? ""
        var cloud = config.cloud
        if let clientId = Self.truthyString(stored["appApiClientId"]) { cloud.clientId = clientId }
        if let secret = Self.truthyString(stored["appApiSecret"]) { cloud.secret = secret }
        cloud.region = Self.truthyString(stored["apiRegion"]) ?? config.bridge.defaultRegion
        let key = ClientKey(identity: identity, password: password, cloud: cloud)
        if let existing = lockedCache(key) { return existing }
        guard let fresh = try? factory(cloud, TuyaCloudCredentials(email: address, password: password,
                                                                    countryCode: identity.country)) else { return nil }
        let saved = session.read()
        if saved.string("email") == address, let sid = saved.string("sid"), !sid.isEmpty {
            _ = await fresh.restoreSession(sid: sid, at: saved.string("at"), savedAt: Self.seconds(saved["savedAt"]))
        }
        return store(key, fresh)
    }

    private func lockedCache(_ key: ClientKey) -> CloudAccount? {
        lock.lock()
        defer { lock.unlock() }
        guard let cached = cached, cached.key == key else { return nil }
        return cached.account
    }

    private func store(_ key: ClientKey, _ account: CloudAccount) -> CloudAccount {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cached, cached.key == key { return cached.account }
        cached = (key, account)
        return account
    }

    // MARK: - Session file

    /// Merges the account (and, when given, the session) into the session file;
    /// keys the file already has stay, in their order.
    func saveSession(_ state: TuyaSessionState?, identity: Identity) throws {
        var saved = session.read()
        if let state = state {
            saved["sid"] = .string(state.sid)
            saved["at"] = .text(state.at)
            saved["savedAt"] = .int(state.savedAt)
        }
        saved["email"] = .text(identity.email)
        saved["countryCode"] = .string(identity.country)
        try session.write(saved)
    }

    // MARK: - Reads

    /// Python `value or None` for a string.
    static func truthyString(_ value: TuyaJSON?) -> String? {
        guard case .string(let text)? = value, !text.isEmpty else { return nil }
        return text
    }

    /// `str(value)` for a present, non-empty scalar (a country code may be a number).
    static func present(_ value: TuyaJSON?) -> String? {
        guard let value = value, value.isTruthy else { return nil }
        return value.scalarText
    }

    private static func seconds(_ value: TuyaJSON?) -> TimeInterval? {
        switch value {
        case .int(let number)?: return TimeInterval(number)
        case .double(let number)?: return number
        default: return nil
        }
    }
}
