import Foundation

/// A command ready to be framed: tinytuya's `generate_payload` result
/// (MessagePayload) for a 3.4 / 3.5 device.
struct TuyaLocalCommandPayload: Equatable {
    var cmd: UInt32
    var payload: [UInt8]
}

/// Payload building and reply parsing for 3.4 / 3.5, following the "v3.4" /
/// "v3.5" overlays of payload_dict in XenonDevice.py (identical for both):
///   DP_QUERY -> command DP_QUERY_NEW, body `{}`
///   CONTROL  -> command CONTROL_NEW,  body `{"protocol":5,"t":<int>,"data":{"dps":{..}}}`
enum TuyaLocalPayloads {
    /// Protocol number tinytuya puts in a CONTROL_NEW body.
    static let controlProtocol = 5

    static func dpQuery() -> TuyaLocalCommandPayload {
        TuyaLocalCommandPayload(cmd: TuyaLocalCommand.dpQueryNew, payload: jsonBytes(.object(TuyaLocalObject())))
    }

    /// `epochSeconds` is tinytuya's `int(time.time())`.
    static func control(dps: TuyaLocalObject, epochSeconds: Int) -> TuyaLocalCommandPayload {
        let body: TuyaLocalValue = .object(TuyaLocalObject([
            ("protocol", .int(controlProtocol)),
            ("t", .int(epochSeconds)),
            ("data", .object(TuyaLocalObject([("dps", .object(dps))])))
        ]))
        return TuyaLocalCommandPayload(cmd: TuyaLocalCommand.controlNew, payload: jsonBytes(body))
    }

    /// tinytuya compacts with `payload.replace(" ", "")`, which also drops
    /// spaces inside string values; the same is done here so the bytes match.
    private static func jsonBytes(_ value: TuyaLocalValue) -> [UInt8] {
        Array(value.compactString().replacingOccurrences(of: " ", with: "").utf8)
    }

    // MARK: - Replies

    /// Why a reply could not be turned into a JSON object.
    enum DecodeFailure: Error, Equatable {
        /// Valid text, but not JSON (tinytuya ERR_JSON); carries the text.
        case invalidJSON(String)
        /// Not decodable at all, or JSON that is not an object (ERR_PAYLOAD).
        case unexpected
    }

    /// Decodes a reply payload (already decrypted) into tinytuya's result
    /// dict: strips the 15-byte version header when present, parses the JSON,
    /// and copies `data.dps` to `dps` when only the nested form is there.
    static func decodeReply(_ plaintext: [UInt8], version: TuyaLocalVersion) throws -> TuyaLocalObject {
        var bytes = plaintext
        let marker = version.markerBytes
        let headerLength = marker.count + TuyaLocalFrame.versionHeaderZeros
        if bytes.starts(with: marker), bytes.count >= headerLength {
            bytes = Array(bytes[headerLength...])
        }
        let text = String(decoding: bytes, as: UTF8.self)
        guard let value = try? TuyaLocalValue.parse(bytes) else {
            throw DecodeFailure.invalidJSON(text)
        }
        guard case .object(var object) = value else { throw DecodeFailure.unexpected }
        if object["dps"] == nil, let nested = object["data"]?.objectValue?["dps"] {
            object["dps"] = nested
        }
        return object
    }
}
