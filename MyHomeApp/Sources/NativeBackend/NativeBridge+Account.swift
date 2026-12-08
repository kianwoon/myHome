import Foundation
import TuyaCloud

/// config, setconfig and appapi_signin: the account settings (bridge.py
/// handle_config :2734, handle_setconfig :2785, handle_appapi_signin :2556);
/// setconfig lives in NativeBridge+SetConfig.swift.
extension NativeBridge {
    // MARK: - config

    /// Non-secret settings plus a masked access secret; credentials never leave in clear.
    func handleConfig() -> TuyaJSONObject {
        let stored = credentialsFile.read()
        let identity = appAPI.identity()
        let signedIn = appAPI.isSessionReady
        let email = identity.email ?? ""
        let settings = TuyaJSON.pairs([
            ("apiKey", stored["apiKey"] ?? .string("")),
            ("apiSecretMasked", .string(maskSecret(stored["apiSecret"]))),
            ("apiRegion", stored["apiRegion"] ?? .string("")),
            ("appApiEmail", .string(email)),
            ("appApiCountryCode", .string(identity.country)),
            ("appApiSignedIn", .bool(signedIn)),
            ("appApiEmailMasked", .string(signedIn ? maskEmail(email) : "")),
            ("devicesPath", .string(roster.fileURL.path)),
            ("pollNotes", .string(config.bridge.pollNotes))
        ])
        return Reply.ok([("config", settings)])
    }

    /// Enough of a secret to recognise it, never the whole.
    func maskSecret(_ secret: TuyaJSON?) -> String {
        guard case .string(let text)? = secret, !text.isEmpty else { return "" }
        let mask = config.bridge.secretMask
        guard text.count > mask.shortLimit else { return mask.ellipsis }
        return String(text.prefix(mask.headLength)) + mask.ellipsis + String(text.suffix(mask.tailLength))
    }

    /// The destination mailbox without the full address.
    func maskEmail(_ email: String) -> String {
        guard let at = email.firstIndex(of: "@") else { return "" }
        let local = email[email.startIndex..<at]
        let domain = email[email.index(after: at)...]
        let ellipsis = config.bridge.secretMask.ellipsis
        guard let first = local.first else { return ellipsis + "@" + domain }
        return String(first) + ellipsis + "@" + domain
    }

    // MARK: - appapi_signin

    /// Passwordless email-code sign-in in two steps. The emailed code is a
    /// one-time credential: never logged, echoed or stored; only the resulting
    /// opaque session is saved, owner-only.
    func handleSignIn(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        switch request.string("step") {
        case "send": return await signInSend(request)
        case "verify": return await signInVerify(request)
        default: return Reply.failure(texts(.stepInvalid))
        }
    }

    private func signInSend(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        let identity = appAPI.identity(request)
        guard let email = identity.email,
              let account = await appAPI.account(email: email, country: identity.country) else {
            return Reply.failure(texts(.emailNotConfigured))
        }
        do { try await account.sendEmailCode() } catch { return Reply.failure(Self.code(of: error)) }
        do { try appAPI.saveSession(nil, identity: identity) } catch {
            return Reply.failure(texts(.sessionWriteFailed) + String(describing: type(of: error)))
        }
        return Reply.ok([("step", .string("sent")), ("email", .string(maskEmail(email)))])
    }

    private func signInVerify(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        guard let code = request.string("code")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !code.isEmpty else { return Reply.failure(texts(.codeRequired)) }
        guard let account = await appAPI.account() else { return Reply.failure(texts(.emailNotConfigured)) }
        do { try await account.login(withCode: code) } catch { return Reply.failure(Self.code(of: error)) }
        let devices: [TuyaDevice]
        do { devices = try await account.devices() } catch { return Reply.failure(Self.code(of: error)) }
        do { try appAPI.saveSession(await account.sessionState(), identity: appAPI.identity()) } catch {
            return Reply.failure(texts(.sessionWriteFailed) + String(describing: type(of: error)))
        }
        return Reply.ok([("step", .string("verified")), ("devices", .int(devices.count))])
    }
}
