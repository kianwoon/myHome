import Foundation
import TuyaCloud

/// config, setconfig and appapi_signin: the account settings (bridge.py
/// handle_config :2734, handle_setconfig :2785, handle_appapi_signin :2556).
///
/// Tuya IoT Core (apiKey / apiSecret OpenAPI) is not part of the native
/// backend: its fields are stored and shown, never used or validated.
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

    // MARK: - setconfig

    /// Fields written to tinytuya.json, in the bridge's order.
    private static let settableFields = ["apiKey", "apiSecret", "apiRegion", "appApiEmail", "appApiCountryCode"]
    /// The App API identity fields: optional, and an empty value clears them.
    private static let optionalFields: Set<String> = ["appApiEmail", "appApiCountryCode"]
    /// The IoT Core fields the native backend cannot validate.
    private static let iotFields: Set<String> = ["apiKey", "apiSecret", "apiRegion"]

    /// Saves the submitted fields. A change to the IoT Core fields is stored but
    /// answers `ok: false`: they cannot be tested here, and nothing falls back to IoT Core.
    func handleSetConfig(_ request: TuyaJSONObject) -> TuyaJSONObject {
        var stored = credentialsFile.read()
        var touchedIoT = false
        for field in Self.settableFields {
            guard let submitted = request[field] else { continue }
            guard case .string(let raw) = submitted else { return Reply.failure(texts.format(.fieldMustBeString, field)) }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.optionalFields.contains(field) {
                if value.isEmpty {
                    stored[field] = nil
                } else if field == "appApiCountryCode" && !value.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    return Reply.failure(texts(.countryDigits))
                } else {
                    stored[field] = .string(value)
                }
                continue
            }
            // An empty secret means "keep the stored one".
            if field == "apiSecret" && value.isEmpty { continue }
            if value.isEmpty { return Reply.failure(texts.format(.fieldRequired, field)) }
            stored[field] = .string(value)
            if Self.iotFields.contains(field) { touchedIoT = true }
        }
        do {
            try credentialsFile.write(stored, indentUnit: Self.credentialsIndent)
        } catch {
            return Reply.failure(texts(.credentialsWriteFailed) + String(describing: type(of: error)))
        }
        if touchedIoT { return Reply.failure(texts(.iotUnavailable)) }
        return Reply.ok([("tested", .bool(false)), ("source", .string(Self.cloudSource))])
    }

    /// tinytuya.json is written with `json.dump(indent=4)`.
    private static let credentialsIndent = "    "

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
