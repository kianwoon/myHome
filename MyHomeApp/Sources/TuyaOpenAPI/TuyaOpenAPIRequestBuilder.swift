import CryptoKit
import Foundation

/// Protocol strings of the Tuya OpenAPI wire format (tinytuya `_tuyaplatform`).
enum TuyaOpenAPIWire {
    static let scheme = "https://"
    static let contentTypeHeader = "Content-type"
    static let signatureHeaders = "Signature-Headers"
    static let secretHeader = "secret"
    static let clientIDHeader = "client_id"
    static let signHeader = "sign"
    static let timeHeader = "t"
    static let signMethodHeader = "sign_method"
    static let modeHeader = "mode"
    static let accessTokenHeader = "access_token"
    static let signMethod = "HMAC-SHA256"
    static let mode = "cors"
    static let jsonContentType = "application/json"
    static let get = "GET"
    static let post = "POST"
    static let put = "PUT"
    static let delete = "DELETE"
    static let defaultVersion = "v1.0"
    static let version11 = "v1.1"
    static let tokenURI = "token?grant_type=1"
    /// tinytuya's error payload texts (the bridge shows them through `error_text`).
    static let noResponse = "no response"
    static let unknownError = "Unknown Error"
    static let tokenFailedPrefix = "Cloud _gettoken() failed: "
    static let invalidResponsePrefix = "Cloud _tuyaplatform() invalid response: "
    static let keyRequired = "Tuya Cloud Key and Secret required"
    static let cloudErrorPrefix = "Error from Tuya Cloud: "
    static let paramsDeviceID = "Missing DeviceID Parameter"
    static let paramsCommand = "Missing DeviceID and/or Command Parameters"
    static let noUID = "Unable to get uid for device list"
    static let noDeviceList = "Unable to get device list"
    /// A reply containing this text means the token expired.
    static let tokenInvalidMarker = "token invalid"
}

/// A query given to `cloudrequest`: a ready string (not URL-encoded, like
/// tinytuya's `str` form) or key/value pairs (sorted by key for the signature,
/// URL-encoded on the wire).
public enum TuyaOpenAPIQuery: Sendable, Equatable {
    case raw(String)
    case params([String: String])
}

/// One fully signed request, before it becomes a `URLRequest`.
struct OAPreparedRequest: Equatable {
    var method: String
    var url: String
    var headers: [String: String]
    var body: String
}

enum TuyaOpenAPIRequestBuilder {
    /// Port of tinytuya's `_tuyaplatform` request construction and signing.
    /// `version` nil means `uri` is a full path ("/v1.3/..."), like `ver=None`.
    static func prepare(host: String, apiKey: String, apiSecret: String, token: String?, timeMs: Int64,
                        action: String, uri: String, version: String?, post: OAJSON?,
                        query: TuyaOpenAPIQuery?, contentType: String?, newSignAlgorithm: Bool) -> OAPreparedRequest {
        var url: String
        if let version = version, !version.isEmpty {
            url = "\(TuyaOpenAPIWire.scheme)\(host)/\(version)/\(uri)"
        } else if uri.hasPrefix("/") {
            url = "\(TuyaOpenAPIWire.scheme)\(host)\(uri)"
        } else {
            url = "\(TuyaOpenAPIWire.scheme)\(host)/\(uri)"
        }
        var signURL = url
        let body = post?.pythonDumps() ?? ""
        let methods = [TuyaOpenAPIWire.get, TuyaOpenAPIWire.post, TuyaOpenAPIWire.put, TuyaOpenAPIWire.delete]
        var action = action
        if !methods.contains(action) {
            action = (post?.isTruthy ?? false) ? TuyaOpenAPIWire.post : TuyaOpenAPIWire.get
        }
        var contentType = contentType
        if action == TuyaOpenAPIWire.post && contentType == nil { contentType = TuyaOpenAPIWire.jsonContentType }

        var headers: [String: String] = [:]
        if let contentType = contentType, !contentType.isEmpty {
            headers[TuyaOpenAPIWire.contentTypeHeader] = contentType
            headers[TuyaOpenAPIWire.signatureHeaders] = TuyaOpenAPIWire.contentTypeHeader
        }
        switch query {
        case .raw(let text)?:
            if !text.isEmpty {
                url += text.hasPrefix("?") ? text : "?" + text
                signURL = url
            }
        case .params(let params)?:
            if !params.isEmpty {
                let keys = params.keys.sorted { Array($0.unicodeScalars.map(\.value)).lexicographicallyPrecedes($1.unicodeScalars.map(\.value)) }
                signURL += "?" + keys.map { "\($0)=\(params[$0] ?? "")" }.joined(separator: "&")
                url += "?" + keys.map { quotePlus($0) + "=" + quotePlus(params[$0] ?? "") }.joined(separator: "&")
            }
        case nil: break
        }

        var payload = apiKey
        if token == nil { headers[TuyaOpenAPIWire.secretHeader] = apiSecret }
        payload += (token ?? "") + String(timeMs)
        if newSignAlgorithm {
            let listed = (headers[TuyaOpenAPIWire.signatureHeaders] ?? "").split(separator: ":", omittingEmptySubsequences: false)
            let lines = listed.compactMap { key in headers[String(key)].map { "\(key):\($0)\n" } }.joined()
            payload += action + "\n" + sha256Hex(body) + "\n" + lines + "\n/" + signedPath(signURL)
        }
        headers[TuyaOpenAPIWire.clientIDHeader] = apiKey
        headers[TuyaOpenAPIWire.signHeader] = sign(payload, secret: apiSecret)
        headers[TuyaOpenAPIWire.timeHeader] = String(timeMs)
        headers[TuyaOpenAPIWire.signMethodHeader] = TuyaOpenAPIWire.signMethod
        headers[TuyaOpenAPIWire.modeHeader] = TuyaOpenAPIWire.mode
        if let token = token { headers[TuyaOpenAPIWire.accessTokenHeader] = token }
        return OAPreparedRequest(method: action, url: url, headers: headers, body: body)
    }

    /// `sign_url.split('//', 1)[-1].split('/', 1)[-1]`: the path and query after the host.
    private static func signedPath(_ signURL: String) -> String {
        let afterScheme = signURL.range(of: "//").map { String(signURL[$0.upperBound...]) } ?? signURL
        guard let slash = afterScheme.firstIndex(of: "/") else { return afterScheme }
        return String(afterScheme[afterScheme.index(after: slash)...])
    }

    private static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func sign(_ payload: String, secret: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: SymmetricKey(data: Data(secret.utf8)))
        return mac.map { String(format: "%02X", $0) }.joined()
    }

    /// Python's `urllib.parse.quote_plus`: unreserved bytes stay, space is "+", the rest %XX.
    static func quotePlus(_ text: String) -> String {
        var out = ""
        for byte in text.utf8 {
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F, 0x2E, 0x2D, 0x7E: out.unicodeScalars.append(Unicode.Scalar(byte))
            case 0x20: out += "+"
            default: out += String(format: "%%%02X", UInt32(byte))
            }
        }
        return out
    }
}
