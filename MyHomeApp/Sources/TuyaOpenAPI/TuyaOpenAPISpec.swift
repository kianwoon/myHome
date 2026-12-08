import Foundation

/// One device's declared capabilities, normalised the way `bridge.py`'s
/// `fetch_spec` does: `spec` is keyed by dp id (as a string) with `code`,
/// `type` and `values` (decoded when it is JSON text); `codes` maps each code
/// the status section declares to its dp id.
public struct TuyaOpenAPISpec: Sendable, Equatable {
    public var spec: OAObject
    public var codes: OAObject

    /// Reads a `/v1.1/devices/{id}/specifications` reply (or its `result`).
    /// Returns nil when there is no `functions` list, like `fetch_spec`'s `(None, None)`.
    public static func parse(_ response: OAJSON) -> TuyaOpenAPISpec? {
        guard let envelope = response.objectValue else { return nil }
        let body = envelope[TuyaOpenAPIKeys.result] ?? response
        guard let functions = body[TuyaOpenAPIKeys.functions]?.arrayValue else { return nil }

        var spec = OAObject()
        for function in functions {
            guard let entry = function.objectValue, let dpID = entry[TuyaOpenAPIKeys.dpID], !dpID.isNull else { continue }
            var values = entry[TuyaOpenAPIKeys.values] ?? .string(TuyaOpenAPIKeys.emptyValues)
            if let text = values.stringValue, let decoded = try? OAJSON.parse(Data(text.utf8)) { values = decoded }
            spec[dpKey(dpID)] = .object(OAObject([
                (TuyaOpenAPIKeys.code, entry[TuyaOpenAPIKeys.code] ?? .string("")),
                (TuyaOpenAPIKeys.type, entry[TuyaOpenAPIKeys.type] ?? .string("")),
                (TuyaOpenAPIKeys.values, values)
            ]))
        }

        var codes = OAObject()
        for item in body[TuyaOpenAPIKeys.status]?.arrayValue ?? [] {
            guard let entry = item.objectValue, let dpID = entry[TuyaOpenAPIKeys.dpID], !dpID.isNull,
                  let code = entry[TuyaOpenAPIKeys.code]?.stringValue, !code.isEmpty else { continue }
            codes[code] = .string(dpKey(dpID))
        }
        return TuyaOpenAPISpec(spec: spec, codes: codes)
    }

    private static func dpKey(_ value: OAJSON) -> String { value.stringValue ?? OAJSON.pythonRepr(value) }
}

extension TuyaOpenAPIClient {
    /// The bridge's `fetch_spec`: GET the v1.1 specifications and normalise them.
    /// nil when the reply has no functions (including a failure reply).
    public func fetchSpec(_ deviceID: String) async throws -> TuyaOpenAPISpec? {
        TuyaOpenAPISpec.parse(try await specifications(deviceID))
    }
}
