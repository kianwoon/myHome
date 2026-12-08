import Foundation
import TuyaCloud
import TuyaOpenAPI

/// setconfig: validate NEW credentials against the real cloud, then persist
/// them (bridge.py handle_setconfig :2785). Never write a credential the cloud
/// has not accepted: a bad secret would otherwise break cloudsync, status
/// badges and specs until a human repairs the file. The current file is left
/// untouched on any failure.
extension NativeBridge {
    /// Fields written to tinytuya.json, in the bridge's order.
    private static let settableFields = ["apiKey", "apiSecret", "apiRegion", "appApiEmail", "appApiCountryCode"]
    /// The App API identity fields: optional, and an empty value clears them.
    private static let optionalFields: Set<String> = ["appApiEmail", "appApiCountryCode"]
    /// tinytuya.json is written with `json.dump(indent=4)`.
    private static let credentialsIndent = "    "

    func handleSetConfig(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        var stored = credentialsFile.read()
        if let failure = applySubmitted(request, to: &stored) { return failure }

        // A live App API session is the cloud test's answer: nothing to try.
        if appAPI.isConfigured && appAPI.isSessionReady { return persist(stored, source: Self.appAPISource) }

        guard let key = stored["apiKey"]?.stringValue, !key.isEmpty,
              let secret = stored["apiSecret"]?.stringValue, !secret.isEmpty else {
            return Reply.failure(texts(.iotKeysRequired))
        }
        guard let region = stored["apiRegion"]?.stringValue, !region.isEmpty else {
            return Reply.failure(texts.format(.fieldRequired, "apiRegion"))
        }
        // A new client built from the submitted credentials, never a cached one.
        guard let client = iot.freshClient(stored) else { return Reply.failure(texts(.authFailed)) }
        do {
            try await client.connect()
            _ = try await client.getdevices()
        } catch {
            return Reply.failure(testFailure(error))
        }
        return persist(stored, source: Self.iotSource)
    }

    /// Applies each submitted field to `stored`; a failure reply when one is invalid.
    private func applySubmitted(_ request: TuyaJSONObject, to stored: inout TuyaJSONObject) -> TuyaJSONObject? {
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
        }
        return nil
    }

    /// Writes the accepted credentials (atomic, owner-only, other fields kept).
    private func persist(_ stored: TuyaJSONObject, source: String) -> TuyaJSONObject {
        do {
            try credentialsFile.write(stored, indentUnit: Self.credentialsIndent)
        } catch {
            return Reply.failure(texts(.credentialsWriteFailed) + String(describing: type(of: error)))
        }
        return Reply.ok([("tested", .bool(true)), ("source", .string(source))])
    }

    /// The error text of a failed test: a refused key or token is "auth failed";
    /// anything else names the tinytuya error number, or the exception type.
    private func testFailure(_ error: Error) -> String {
        let prefix = texts(.cloudTestFailed)
        guard let failure = error as? TuyaOpenAPIError else { return prefix + ": " + String(describing: type(of: error)) }
        switch failure.kind {
        case .tinytuya, .config:
            let number = failure.number
            if number == TuyaOpenAPIErrorNumber.cloudKey || number == TuyaOpenAPIErrorNumber.cloudToken {
                return texts(.authFailed)
            }
            return prefix + ": " + (number.map(String.init) ?? "")
        case .transport, .malformed:
            return prefix + ": " + (failure.payload ?? failure.message)
        case .rawBody, .noResponse:
            return prefix
        }
    }
}
