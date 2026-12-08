import Foundation

/// tinytuya's cloud error numbers (`error_helper.py`), as `Err` carries them.
/// The matching texts come from `TuyaOpenAPIConfig.errorMessages`.
public enum TuyaOpenAPIErrorNumber {
    public static let cloudKey = 909
    public static let cloudResponse = 910
    public static let cloudToken = 911
    public static let params = 912
    public static let cloud = 913
}

/// A failed IoT Core call. `errorDict` is the same `{"Error", "Err", "Payload"}`
/// dict tinytuya returns, so a caller can build the bridge's error text
/// (`Error: Err: Payload`); the server's own `code`/`msg` are kept separately.
/// Never holds a token or secret.
public struct TuyaOpenAPIError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Kind: String, Equatable, Sendable {
        /// Missing key/secret, or an unusable config (a Python `TypeError`).
        case config
        /// A tinytuya `error_json` (909-913).
        case tinytuya
        /// A raw Tuya failure body (e.g. quota exhausted) passed back unchanged.
        case rawBody
        /// tinytuya returned `None`: token could not be renewed, or no token.
        case noResponse
        /// The HTTP transport failed (a Python `requests` exception).
        case transport
        /// A reply that tinytuya would have crashed on (`KeyError`/`TypeError`).
        case malformed
    }

    public var kind: Kind
    /// tinytuya's `Err` number, when the failure maps to one.
    public var number: Int?
    /// tinytuya's `Error` text for `number` (from the config's table), or the kind name.
    public var message: String
    public var payload: String?
    /// The server's `code` and `msg`, when a reply carried them.
    public var serverCode: String?
    public var serverMessage: String?
    /// For `.rawBody`: the whole failure reply.
    public var body: OAJSON?

    public init(kind: Kind, number: Int? = nil, message: String? = nil, payload: String? = nil,
                serverCode: String? = nil, serverMessage: String? = nil, body: OAJSON? = nil) {
        self.kind = kind
        self.number = number
        self.message = message ?? kind.rawValue
        self.payload = payload
        self.serverCode = serverCode
        self.serverMessage = serverMessage
        self.body = body
    }

    /// tinytuya's `error_json(number, payload)`; `server` is the reply that caused it.
    static func tinytuya(_ number: Int, _ payload: String, config: TuyaOpenAPIConfig,
                         server: OAJSON? = nil) -> TuyaOpenAPIError {
        TuyaOpenAPIError(kind: .tinytuya, number: number, message: config.errorMessage(number), payload: payload,
                         serverCode: server.flatMap(serverCode(of:)),
                         serverMessage: server?[TuyaOpenAPIKeys.msg]?.stringValue)
    }

    /// A reply that is not the success envelope, kept whole with its server code/msg.
    static func raw(_ body: OAJSON) -> TuyaOpenAPIError {
        TuyaOpenAPIError(kind: .rawBody, serverCode: serverCode(of: body),
                         serverMessage: body[TuyaOpenAPIKeys.msg]?.stringValue, body: body)
    }

    static func config(_ field: String) -> TuyaOpenAPIError {
        TuyaOpenAPIError(kind: .config, number: TuyaOpenAPIErrorNumber.cloudKey, payload: field)
    }

    static func malformed(_ what: String) -> TuyaOpenAPIError {
        TuyaOpenAPIError(kind: .malformed, payload: what)
    }

    static let noResponse = TuyaOpenAPIError(kind: .noResponse)

    /// Only the exception class name (and a URLError's code, so a host can tell a timeout
    /// from an unreachable host) travels: a URLError's text carries the signed URL.
    static func transport(_ error: Error) -> TuyaOpenAPIError {
        TuyaOpenAPIError(kind: .transport, payload: String(describing: type(of: error)),
                         serverCode: (error as? URLError).map { String($0.code.rawValue) })
    }

    static func serverCode(of body: OAJSON) -> String? {
        switch body[TuyaOpenAPIKeys.code] {
        case .some(.int(let value)): return String(value)
        case .some(.string(let value)): return value
        default: return nil
        }
    }

    /// The dict tinytuya hands back: `{"Error", "Err", "Payload"}`, or for a raw
    /// failure body the body itself.
    public var errorDict: OAJSON {
        if kind == .rawBody, let body = body { return body }
        var dict = OAObject()
        dict["Error"] = .string(message)
        dict["Err"] = number.map { .string(String($0)) } ?? .null
        dict["Payload"] = payload.map { .string($0) } ?? .null
        return .object(dict)
    }

    /// The bridge's `error_text`: the non-empty "Error", "Err", "Payload" joined by ": ".
    /// A raw failure body has none of those keys, so it yields an empty string (the
    /// bridge then shows its own "did not respond" text).
    public var text: String {
        guard kind != .rawBody else { return "" }
        var parts = [message]
        if let number = number { parts.append(String(number)) }
        if let payload = payload, !payload.isEmpty { parts.append(payload) }
        return parts.joined(separator: ": ")
    }

    public var description: String { "TuyaOpenAPIError(\(text))" }
}
