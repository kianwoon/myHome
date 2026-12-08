import Foundation

/// One App API call before it is turned into a request.
struct TuyaCall {
    let action: String
    let version: String
    /// Serialised once; the same bytes are signed and sent.
    let payload: TuyaJSON?
    /// Extra query parameters in order (for example the home id).
    let extraParams: [(String, TuyaJSON)]
    let requiresSession: Bool

    init(_ action: String, version: String, payload: TuyaJSON? = nil,
         extraParams: [(String, TuyaJSON)] = [], requiresSession: Bool = true) {
        self.action = action
        self.version = version
        self.payload = payload
        self.extraParams = extraParams
        self.requiresSession = requiresSession
    }
}

/// Builds the signed POST for one call, ported from TuyaAppAPI._api.
struct TuyaRequestBuilder: Sendable {
    let config: TuyaCloudConfig
    let endpoint: URL

    init(config: TuyaCloudConfig) throws {
        self.config = config
        self.endpoint = try config.endpointURL()
    }

    /// Query: a, clientId, v, time, extras, requestId, sid, sign (in that order).
    /// Body: postData only, form-encoded; absent when there is no payload.
    /// `requestId` (signed, as the official app sends it) keeps two identical
    /// calls in the same second distinct: the server rejects a repeated
    /// signature with REPEATED_REQUEST. Nil keeps the appapi.py wire shape.
    func build(_ call: TuyaCall, sid: String?, now: TimeInterval,
               requestId: String? = nil) throws -> URLRequest {
        var params: [(String, String)] = [
            ("a", call.action),
            ("clientId", config.clientId),
            ("v", call.version),
            ("time", String(Int(now.rounded(.down))))
        ]
        if let language = config.language, !language.isEmpty {
            params.append(("lang", language))
        }
        for (key, value) in call.extraParams {
            guard let text = value.pythonString else { throw TuyaCloudError.badResponse() }
            if let index = params.firstIndex(where: { $0.0 == key }) {
                params[index].1 = text
            } else {
                params.append((key, text))
            }
        }
        var body: [(String, String)] = []
        if let payload = call.payload {
            body.append((TuyaSigning.postDataKey, payload.compactString()))
        }
        if let requestId = requestId {
            params.append(("requestId", requestId))
        }
        if call.requiresSession {
            guard let sid = sid, !sid.isEmpty else { throw TuyaCloudError.session("NO_SESSION") }
            params.append(("sid", sid))
        }
        let signature = TuyaSigning.sign(params + body, secret: config.secret)
        params.append(("sign", signature))

        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw TuyaCloudError.config("endpointTemplate")
        }
        components.percentEncodedQuery = TuyaSigning.formEncode(params)
        guard let url = components.url else { throw TuyaCloudError.config("endpointTemplate") }

        var request = URLRequest(url: url, timeoutInterval: config.requestTimeoutSeconds)
        request.httpMethod = "POST"
        request.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")
        if !body.isEmpty {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(TuyaSigning.formEncode(body).utf8)
        }
        return request
    }
}
