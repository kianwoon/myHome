import Foundation
import TuyaCloud
import TuyaOpenAPI

/// How an IoT Core attempt failed, in the three shapes bridge.py tells apart:
/// a Python exception (`make_cloud` could not build the client, or the HTTP
/// layer raised), an error reply (tinytuya's error dict, a raw Tuya failure
/// body, or None), and, in `RemoteFailure`, an App API error string.
struct IoTFailure: Equatable {
    enum Kind: Equatable {
        /// What the bridge shows of the exception: its type name.
        case exception(String)
        case reply(TuyaOpenAPIError?)
    }

    var kind: Kind
    /// bridge.py `_appapi_allowed`: false for a local configuration problem the
    /// App API would hit identically (missing key or secret, error 909, None).
    var allowsAppAPI: Bool
    /// The request got no answer (timeout, no connection), as opposed to a refusal.
    var isUnreached = false

    /// Classifies a thrown IoT Core error. `wrapped` is a call the bridge made
    /// inside its own `primary()` (status, set, cloudstatus), where a missing
    /// reply is raised as a ValueError and so is retried.
    static func classify(_ error: Error, wrapped: Bool, unconfigured: String) -> IoTFailure {
        guard let failure = error as? TuyaOpenAPIError else {
            return IoTFailure(kind: .exception(String(describing: type(of: error))), allowsAppAPI: true)
        }
        switch failure.kind {
        case .config:
            return IoTFailure(kind: .exception(unconfigured), allowsAppAPI: false)
        case .tinytuya:
            return IoTFailure(kind: .reply(failure), allowsAppAPI: failure.number != TuyaOpenAPIErrorNumber.cloudKey)
        case .rawBody:
            // A reply that was not JSON arrives as tinytuya's 909 dict: a local
            // problem like a missing key, so not retried (`_appapi_allowed`).
            let invalid = failure.body?["Err"]?.stringValue == String(TuyaOpenAPIErrorNumber.cloudKey)
            return IoTFailure(kind: .reply(failure), allowsAppAPI: wrapped || !invalid)
        case .noResponse:
            return IoTFailure(kind: .reply(failure), allowsAppAPI: wrapped)
        case .transport, .malformed:
            return IoTFailure(kind: .exception(failure.payload ?? failure.message), allowsAppAPI: true,
                              isUnreached: failure.kind == .transport)
        }
    }

    /// A reply the bridge judged unusable (an `ok` check that failed): a dict, retried.
    static let unusable = IoTFailure(kind: .reply(nil), allowsAppAPI: true)

    /// bridge.py `_cloud_error_detail` of an error reply, or the exception's name.
    var detail: String {
        switch kind {
        case .exception(let name): return name
        case .reply(let error): return IoTCore.errorDetail(error)
        }
    }
}

/// The IoT Core client of the bridge (bridge.py make_cloud): built from
/// tinytuya.json, one per credential set so a fetched token is reused between
/// commands and renewed by the client itself when the server refuses it.
final class IoTCore: @unchecked Sendable {
    private struct Key: Equatable {
        let region: String
        let apiKey: String
        let apiSecret: String
        let deviceID: String?
    }

    let credentials: JSONFile
    private let config: TuyaOpenAPIConfig
    private let transport: TuyaOpenAPITransport
    private let clock: TuyaOpenAPIClock
    private let lock = NSLock()
    private var cached: (key: Key, client: TuyaOpenAPIClient)?

    init(credentials: JSONFile, config: TuyaOpenAPIConfig, transport: TuyaOpenAPITransport, clock: TuyaOpenAPIClock) {
        self.credentials = credentials
        self.config = config
        self.transport = transport
        self.clock = clock
    }

    /// The client for tinytuya.json's credentials; nil when they cannot make one
    /// (no file, no key or secret, no region), which bridge.py raises as an exception.
    func client() -> TuyaOpenAPIClient? {
        guard let key = Self.key(credentials.read()) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let cached = cached, cached.key == key { return cached.client }
        guard let fresh = try? build(key) else { return nil }
        cached = (key, fresh)
        return fresh
    }

    /// A new, uncached client for a credential set (the setconfig test), or nil
    /// when the set is unusable.
    func freshClient(_ stored: TuyaJSONObject) -> TuyaOpenAPIClient? {
        Self.key(stored).flatMap { try? build($0) }
    }

    private func build(_ key: Key) throws -> TuyaOpenAPIClient {
        try TuyaOpenAPIClient(
            config: config,
            credentials: TuyaOpenAPICredentials(apiRegion: key.region, apiKey: key.apiKey, apiSecret: key.apiSecret,
                                                apiDeviceID: key.deviceID),
            transport: transport, clock: clock)
    }

    /// Key and secret must be non-empty strings and the region a string, as
    /// tinytuya.Cloud needs them; a device id is optional.
    private static func key(_ stored: TuyaJSONObject) -> Key? {
        guard case .string(let apiKey)? = stored["apiKey"], !apiKey.isEmpty,
              case .string(let apiSecret)? = stored["apiSecret"], !apiSecret.isEmpty,
              case .string(let region)? = stored["apiRegion"] else { return nil }
        return Key(region: region, apiKey: apiKey, apiSecret: apiSecret, deviceID: stored["apiDeviceID"]?.stringValue)
    }

    // MARK: - Error text

    /// bridge.py `_cloud_error_detail`: message-only, never credentials.
    static func errorDetail(_ error: TuyaOpenAPIError?) -> String {
        guard let error = error else { return unexpectedResponse }
        if let body = error.body {
            let message = [body["msg"], body["message"]].compactMap { $0 }.first { $0.isTruthy }
            if let message = message {
                let text = message.stringValue ?? ""
                if let code = body["code"], !code.isNull { return "Code \(repr(code)): \(text)" }
                return text
            }
        }
        if let payload = error.payload, !payload.isEmpty { return payload }
        if !error.message.isEmpty, error.kind == .tinytuya { return error.message }
        return unexpectedResponse
    }

    private static let unexpectedResponse = "unexpected response"

    /// Python `%r` of a reply `code`.
    private static func repr(_ value: OAJSON) -> String {
        switch value {
        case .string(let text): return OAJSON.pythonRepr(string: text)
        case .int(let number): return String(number)
        default: return value.pythonDumps()
        }
    }
}

/// OAJSON (IoT Core) and TuyaJSON (App API, the bridge's own) are the same
/// shape in two modules; these cross between them through JSON text.
enum IoTJSON {
    static func tuya(_ value: OAJSON) -> TuyaJSON {
        (try? TuyaJSON.parse(value.pythonDumps())) ?? .null
    }

    static func oa(_ value: TuyaJSON) -> OAJSON {
        (try? OAJSON.parse(Data(value.compactString().utf8))) ?? .null
    }

    static func tuyaObject(_ value: OAObject) -> TuyaJSONObject {
        tuya(.object(value)).objectValue ?? TuyaJSONObject()
    }
}
