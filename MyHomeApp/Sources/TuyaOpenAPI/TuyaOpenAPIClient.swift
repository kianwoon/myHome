import Foundation

/// Tuya IoT Core (OpenAPI, apiKey/apiSecret) client: a Swift port of
/// tinytuya's `Cloud` as `bridge.py` uses it. Foundation + CryptoKit only.
///
/// Like tinytuya the token is fetched once on first use (the constructor's
/// job there) and renewed once when a reply says "token invalid". Time comes
/// from the injected clock and HTTP from the injected transport. No secret or
/// token is ever logged, described or put in an error.
public actor TuyaOpenAPIClient {
    let config: TuyaOpenAPIConfig
    let credentials: TuyaOpenAPICredentials
    let host: String
    private let transport: TuyaOpenAPITransport
    private let clock: TuyaOpenAPIClock
    private let newSignAlgorithm: Bool
    private var token: String?
    /// The token fetch in flight, shared by concurrent callers so one fetch serves them all.
    private var tokenTask: Task<String, Error>?
    /// tinytuya's `cloud.error`: the last token or reply failure, nil after a good reply.
    public private(set) var lastError: TuyaOpenAPIError?

    /// - Parameter initialToken: a token from an earlier run; renewed if the server rejects it.
    public init(config: TuyaOpenAPIConfig, credentials: TuyaOpenAPICredentials, initialToken: String? = nil,
                newSignAlgorithm: Bool = true, transport: TuyaOpenAPITransport = TuyaOpenAPIURLSessionTransport(),
                clock: TuyaOpenAPIClock = TuyaOpenAPISystemClock()) throws {
        try config.validate()
        guard !credentials.apiKey.isEmpty, !credentials.apiSecret.isEmpty else {
            throw TuyaOpenAPIError(kind: .config, number: TuyaOpenAPIErrorNumber.cloudKey,
                                   message: config.errorMessage(TuyaOpenAPIErrorNumber.cloudKey),
                                   payload: TuyaOpenAPIWire.keyRequired)
        }
        self.config = config
        self.credentials = credentials
        self.host = config.host(forRegion: credentials.apiRegion)
        self.transport = transport
        self.clock = clock
        self.newSignAlgorithm = newSignAlgorithm
        self.token = initialToken
    }

    /// True once a token is held (tinytuya: `cloud.token` is truthy).
    public var hasToken: Bool { token != nil }

    /// Fetches a token now (tinytuya `_gettoken`). Throws the 911 error on refusal.
    public func connect() async throws {
        try await acquireToken()
    }

    /// Generic signed call (tinytuya `cloudrequest`): returns the parsed reply
    /// as-is, including a `success: false` failure body, for the caller to judge.
    /// `action` nil is POST when `post` is non-empty, else GET.
    public func cloudrequest(_ url: String, action: String? = nil, post: OAJSON? = nil,
                             query: TuyaOpenAPIQuery? = nil) async throws -> OAJSON {
        try await requireToken()
        let method = action ?? ((post?.isTruthy ?? false) ? TuyaOpenAPIWire.post : TuyaOpenAPIWire.get)
        guard let reply = try await platform(url, action: method, post: post, version: nil, query: query) else {
            throw TuyaOpenAPIError.noResponse
        }
        return reply
    }

    // MARK: - Internals shared by the call families

    /// Holds a token or fetches one (tinytuya's constructor did this once per
    /// `Cloud`; the bridge builds a new `Cloud` per call, so a missing token is
    /// retried on every call here). The failure is thrown as it happened.
    func requireToken() async throws {
        if token == nil { try await acquireToken() }
        guard token != nil else { throw lastError ?? TuyaOpenAPIError.noResponse }
    }

    /// Runs one token fetch at a time: callers arriving while it is in flight await the same result.
    private func acquireToken() async throws {
        if let running = tokenTask {
            _ = try await running.value
            return
        }
        let task = Task { () throws -> String in
            defer { self.tokenTask = nil }
            return try await self.fetchToken()
        }
        tokenTask = task
        _ = try await task.value
    }

    private func fetchToken() async throws -> String {
        let reply: OAJSON?
        do {
            reply = try await platform(TuyaOpenAPIWire.tokenURI, action: TuyaOpenAPIWire.get, post: nil,
                                       version: TuyaOpenAPIWire.defaultVersion, query: nil, authenticated: false)
        } catch {
            token = nil
            throw error
        }
        guard let reply = reply, reply.isTruthy, reply.isSuccess else {
            let shown = (reply?.isTruthy ?? false) ? OAJSON.pythonRepr(reply?[TuyaOpenAPIKeys.msg]) : OAJSON.pythonRepr(string: TuyaOpenAPIWire.noResponse)
            let error = TuyaOpenAPIError.tinytuya(TuyaOpenAPIErrorNumber.cloudToken,
                                                  TuyaOpenAPIWire.tokenFailedPrefix + shown, config: config, server: reply)
            token = nil
            lastError = error
            throw error
        }
        guard let fresh = reply.result?[TuyaOpenAPIKeys.accessToken]?.stringValue else { throw TuyaOpenAPIError.malformed("token reply") }
        token = fresh
        return fresh
    }

    /// Port of `_tuyaplatform`: sign, send, renew an invalid token once, parse.
    /// nil is tinytuya's `None` (the token could not be renewed).
    func platform(_ uri: String, action: String = TuyaOpenAPIWire.get, post: OAJSON? = nil,
                  version: String? = TuyaOpenAPIWire.defaultVersion, query: TuyaOpenAPIQuery? = nil,
                  contentType: String? = nil, authenticated: Bool = true, recursive: Bool = false) async throws -> OAJSON? {
        let prepared = TuyaOpenAPIRequestBuilder.prepare(
            host: host, apiKey: credentials.apiKey, apiSecret: credentials.apiSecret,
            token: authenticated ? token : nil,
            timeMs: clock.nowMilliseconds(), action: action, uri: uri, version: version, post: post, query: query,
            contentType: contentType, newSignAlgorithm: newSignAlgorithm)
        let data = try await send(prepared)
        if authenticated, String(decoding: data, as: UTF8.self).contains(TuyaOpenAPIWire.tokenInvalidMarker) {
            if recursive { return nil }
            do {
                try await acquireToken()
            } catch let error as TuyaOpenAPIError where error.kind == .tinytuya {
                return nil // renewal refused: tinytuya returns None here
            }
            guard token != nil else { return nil }
            return try await platform(uri, action: action, post: post, version: version, query: query,
                                      contentType: contentType, authenticated: true, recursive: true)
        }
        do {
            let parsed = try OAJSON.parse(data)
            lastError = nil
            return parsed
        } catch {
            let failure = TuyaOpenAPIError.tinytuya(
                TuyaOpenAPIErrorNumber.cloudKey,
                TuyaOpenAPIWire.invalidResponsePrefix + OAJSON.pythonRepr(bytes: data), config: config)
            lastError = failure
            return failure.errorDict
        }
    }

    private func send(_ prepared: OAPreparedRequest) async throws -> Data {
        guard let url = URL(string: prepared.url) ?? percentEncodedURL(prepared.url) else {
            throw TuyaOpenAPIError.malformed("request url")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: config.requestTimeoutSeconds)
        request.httpMethod = prepared.method
        for (name, value) in prepared.headers { request.setValue(value, forHTTPHeaderField: name) }
        // tinytuya sends no body with GET (the empty/unused body is still signed).
        if prepared.method != TuyaOpenAPIWire.get, !prepared.body.isEmpty { request.httpBody = Data(prepared.body.utf8) }
        do {
            return try await transport.send(request)
        } catch {
            throw TuyaOpenAPIError.transport(error)
        }
    }

    /// A raw (non-encoded) query string tinytuya passed through verbatim; requests would quote it.
    private func percentEncodedURL(_ text: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(charactersIn: "#")
        return text.addingPercentEncoding(withAllowedCharacters: allowed).flatMap(URL.init(string:))
    }
}

extension OAJSON {
    /// `"%r" % value` for the scalar shapes tinytuya's messages carry.
    static func pythonRepr(_ value: OAJSON?) -> String {
        switch value {
        case .none, .some(.null): return "None"
        case .some(.string(let text)): return pythonRepr(string: text)
        case .some(.bool(let flag)): return flag ? "True" : "False"
        case .some(.int(let number)): return String(number)
        case .some(let other): return other.pythonDumps()
        }
    }
}
