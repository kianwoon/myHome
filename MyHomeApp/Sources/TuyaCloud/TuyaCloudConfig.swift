import Foundation

/// Everything the client needs that is not protocol structure. The caller
/// supplies it (decoded from JSON or a plist bundled with the app); nothing
/// here has a built-in default, so a missing value is a thrown config error.
public struct TuyaCloudConfig: Sendable, Codable, Equatable {
    public var clientId: String
    public var secret: String
    /// Region token substituted into the endpoint template.
    public var region: String
    /// Endpoint URL with a single percent-s placeholder for the region.
    public var endpointTemplate: String
    public var userAgent: String
    /// Version sent with actions that do not pin their own.
    public var apiVersion: String
    /// Version sent with timer group add/update.
    public var timerVersion: String
    /// Timer type sent with every timer call.
    public var timerType: String
    public var requestTimeoutSeconds: Double
    /// A password session older than this is refreshed before the roster call.
    public var sessionTTLSeconds: Double
    /// Sent (signed) as "lang" so schema names come back in this language;
    /// nil sends nothing and the server picks its regional default.
    public var language: String?

    public init(clientId: String, secret: String, region: String, endpointTemplate: String,
                userAgent: String, apiVersion: String, timerVersion: String, timerType: String,
                requestTimeoutSeconds: Double, sessionTTLSeconds: Double) {
        self.clientId = clientId
        self.secret = secret
        self.region = region
        self.endpointTemplate = endpointTemplate
        self.userAgent = userAgent
        self.apiVersion = apiVersion
        self.timerVersion = timerVersion
        self.timerType = timerType
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.sessionTTLSeconds = sessionTTLSeconds
    }

    /// Decodes a JSON config; a missing or mistyped key throws a config error
    /// naming the key only.
    public static func decode(json data: Data) throws -> TuyaCloudConfig {
        try validated { try JSONDecoder().decode(TuyaCloudConfig.self, from: data) }
    }

    /// Decodes a property-list config (XML or binary).
    public static func decode(plist data: Data) throws -> TuyaCloudConfig {
        try validated { try PropertyListDecoder().decode(TuyaCloudConfig.self, from: data) }
    }

    private static func validated(_ decode: () throws -> TuyaCloudConfig) throws -> TuyaCloudConfig {
        let config: TuyaCloudConfig
        do {
            config = try decode()
        } catch let error as DecodingError {
            throw TuyaCloudError.config(fieldName(of: error))
        } catch {
            throw TuyaCloudError.config("document")
        }
        try config.validate()
        return config
    }

    private static func fieldName(of error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, _): return key.stringValue
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            return context.codingPath.last?.stringValue ?? "document"
        @unknown default: return "document"
        }
    }

    /// Throws a config error naming the first empty or unusable field.
    public func validate() throws {
        let required: [(String, String)] = [
            ("clientId", clientId), ("secret", secret), ("region", region),
            ("endpointTemplate", endpointTemplate), ("userAgent", userAgent),
            ("apiVersion", apiVersion), ("timerVersion", timerVersion), ("timerType", timerType)
        ]
        for (name, value) in required where value.trimmingCharacters(in: .whitespaces).isEmpty {
            throw TuyaCloudError.config(name)
        }
        guard requestTimeoutSeconds > 0 else { throw TuyaCloudError.config("requestTimeoutSeconds") }
        guard sessionTTLSeconds > 0 else { throw TuyaCloudError.config("sessionTTLSeconds") }
        _ = try endpointURL()
    }

    /// The endpoint with the region substituted in.
    func endpointURL() throws -> URL {
        let text = endpointTemplate.replacingOccurrences(of: "%s", with: region)
        guard let url = URL(string: text), url.scheme != nil, url.host != nil else {
            throw TuyaCloudError.config("endpointTemplate")
        }
        return url
    }
}

extension TuyaCloudConfig: CustomStringConvertible, CustomDebugStringConvertible {
    /// Never prints the secret or client id.
    public var description: String { "TuyaCloudConfig(redacted)" }
    public var debugDescription: String { description }
}

extension TuyaCloudCredentials: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { "TuyaCloudCredentials(redacted)" }
    public var debugDescription: String { description }
}

extension TuyaSessionState: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { "TuyaSessionState(redacted)" }
    public var debugDescription: String { description }
}

/// Account identity. Password may be empty for passwordless (email-code)
/// accounts; such a session cannot be refreshed without a fresh emailed code.
public struct TuyaCloudCredentials: Sendable, Codable, Equatable {
    public var email: String
    public var password: String
    public var countryCode: String

    public init(email: String, password: String = "", countryCode: String = "") {
        self.email = email
        self.password = password
        self.countryCode = countryCode
    }
}

/// Session material for the caller to persist (the iOS app keeps it in the
/// Keychain). The sid is a secret: store it only in owner-only storage.
public struct TuyaSessionState: Sendable, Codable, Equatable {
    public let sid: String
    public let at: String?
    /// Unix seconds when the session was created.
    public let savedAt: Int

    public init(sid: String, at: String? = nil, savedAt: Int) {
        self.sid = sid
        self.at = at
        self.savedAt = savedAt
    }
}
