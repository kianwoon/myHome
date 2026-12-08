import Foundation

extension TuyaCloudClient {
    /// Password login: fetches the RSA key and token, then signs in.
    /// On failure the session is cleared and the error thrown.
    public func login() async throws {
        do {
            try await performPasswordLogin()
        } catch {
            sid = nil
            throw error
        }
    }

    /// Requests a passwordless email login code. The code is generated
    /// server-side and never appears in the reply.
    public func sendEmailCode() async throws {
        _ = try await api(
            TuyaCall("tuya.m.user.email.code.send", version: config.apiVersion,
                     payload: .object(identityPayload()), requiresSession: false),
            errorNumber: TuyaErrorNumber.cloudToken)
    }

    /// Exchanges an emailed code for a session, stored like a password login.
    public func login(withCode code: String) async throws {
        var payload = identityPayload()
        payload["code"] = .string(code)
        do {
            let info = try await api(
                TuyaCall("thing.m.user.email.code.login", version: config.apiVersion,
                         payload: .object(payload), requiresSession: false),
                errorNumber: TuyaErrorNumber.cloudToken)
            try storeSession(info)
        } catch {
            sid = nil
            throw error
        }
    }

    private func identityPayload() -> TuyaJSONObject {
        TuyaJSONObject([
            ("countryCode", .string(credentials.countryCode)),
            ("email", .string(credentials.email))
        ])
    }

    private func performPasswordLogin() async throws {
        let tokenInfo = try await api(
            TuyaCall("tuya.m.user.email.token.create", version: config.apiVersion,
                     payload: .object(identityPayload()), requiresSession: false),
            errorNumber: TuyaErrorNumber.cloudToken)
        guard let info = tokenInfo.objectValue else { throw TuyaCloudError.badResponse() }
        let modulus = Self.truthyText(info["publicKey"]) ?? Self.truthyText(info["pbKey"])
        guard let modulus = modulus,
              let exponent = Self.truthyText(info["exponent"]),
              let token = Self.truthyText(info["token"]) else {
            throw TuyaCloudError.badResponse()
        }
        let encrypted = try TuyaRSA.encryptPassword(
            modulus: modulus, exponent: exponent, password: credentials.password)
        let payload = TuyaJSON.object(TuyaJSONObject([
            ("countryCode", .string(credentials.countryCode)),
            ("email", .string(credentials.email)),
            ("ifencrypt", .int(1)),
            ("options", .string("{\"group\": 1}")),
            ("passwd", .string(encrypted)),
            ("token", .string(token))
        ]))
        let loginInfo = try await api(
            TuyaCall("tuya.m.user.email.password.login", version: config.apiVersion,
                     payload: payload, requiresSession: false),
            errorNumber: TuyaErrorNumber.cloudToken)
        try storeSession(loginInfo)
    }

    /// Adopts sid/at from a login reply; both are opaque server tokens.
    private func storeSession(_ info: TuyaJSON) throws {
        guard let object = info.objectValue else { throw TuyaCloudError.badResponse() }
        guard let newSid = object["sid"]?.stringValue, !newSid.isEmpty else {
            throw TuyaCloudError(code: "NO_SESSION", number: TuyaErrorNumber.cloudToken)
        }
        sid = newSid
        let access = object["at"]?.stringValue
        accessToken = (access?.isEmpty == false) ? access : nil
        sidTime = clock.now()
    }

    /// A truthy scalar as text (Python `value or None`, then int()/str()).
    static func truthyText(_ value: TuyaJSON?) -> String? {
        guard let value = value, value.isTruthy else { return nil }
        return value.pythonString
    }
}
