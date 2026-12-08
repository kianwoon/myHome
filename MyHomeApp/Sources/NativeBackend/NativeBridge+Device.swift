import Foundation
import TuyaCloud
import TuyaLocal

/// status and set: the local exchange first, then the App API, with the
/// bridge's reply rules (bridge.py handle_status :521, handle_set :596).
///
/// A local failure falls back to the cloud, but when the cloud cannot answer
/// either, the reply carries the ORIGINAL local error. A cloud success adds
/// `via`. A device whose local server is wedged (a recent 914) goes
/// cloud-first, with backoff, and a cloud miss falls through to local.
extension NativeBridge {
    /// The `error_text` of a failed local exchange: "<text>: <code>[: <payload>]".
    func localErrorText(_ error: TuyaLocalError) -> String {
        var parts: [String] = []
        if error.message != String(error.code) { parts.append(error.message) }
        parts.append(String(error.code))
        if let payload = error.payload, !payload.isEmpty { parts.append(payload) }
        return parts.joined(separator: ": ")
    }

    /// Why there is no local path, in the bridge's words. A device without a
    /// key fails the handshake as 914; an unsupported version has no
    /// tinytuya analogue (the Python bridge would try an older protocol).
    func noPathText(_ reason: NoLocalPathReason) -> String {
        switch reason {
        case .noKey:
            let code = TuyaLocalErrorCode.keyOrVersion
            return localErrorText(TuyaLocalError(code: code, message: config.backend.local.errorTexts[String(code)]))
        case .unsupportedVersion: return texts(.noLocalVersion)
        case .unknownDevice: return texts(.unknownDevice)
        case .noAddress: return texts(.noKnownIP)
        }
    }

    // MARK: - status

    func handleStatus(_ id: String) async -> TuyaJSONObject {
        guard let device = entry(id) else { return Reply.failure(texts(.unknownDevice)) }
        guard device.ip != nil else { return Reply.failure(texts(.noKnownIP)) }
        if exchange.shouldSkipLocal(id), case .value(let dps) = await cloudStatus(id) {
            return Reply.ok([("dps", .object(dps)), ("via", .string(Self.cloudSource))])
        }
        let localError: String
        switch await exchange.status(id: id) {
        case .ok(let dps):
            return Reply.ok([("dps", .object(BridgeJSON.jsonObject(dps)))])
        case .failed(let error):
            localError = localErrorText(error)
        case .noLocalPath(let reason):
            localError = noPathText(reason)
        }
        switch await cloudStatus(id) {
        case .value(let dps):
            return Reply.ok([("dps", .object(dps)), ("via", .string(Self.cloudSource))])
        case .failed(_, let hint):
            return Reply.failure(localError, hint: hint)
        }
    }

    /// dps keyed by dp id from the App API detail call.
    private func cloudStatus(_ id: String) async -> CloudOutcome<TuyaJSONObject> {
        await cloud { try await $0.deviceStatus(deviceId: id) }
    }

    /// The `via` of a reply the App API answered (every cloud path is the App API).
    static let cloudSource = "appapi"

    // MARK: - set

    func handleSet(_ id: String, dps: TuyaJSON?) async -> TuyaJSONObject {
        guard let device = entry(id) else { return Reply.failure(texts(.unknownDevice)) }
        guard device.ip != nil else { return Reply.failure(texts(.noKnownIP)) }
        guard let dps = dps?.objectValue, !dps.isEmpty, let local = BridgeJSON.localDPS(dps) else {
            return Reply.failure(texts(.dpsRequired))
        }
        if exchange.shouldSkipLocal(id), case .value = await cloudSet(id, dps) {
            return Reply.ok([("via", .string(Self.cloudSource))])
        }
        var localError = texts(.setFailed)
        switch await exchange.set(id: id, dps: local) {
        case .ok(let outcome):
            var pairs: [(String, TuyaJSON)] = []
            if let echoed = outcome.dps { pairs.append(("dps", .object(BridgeJSON.jsonObject(echoed)))) }
            pairs.append(("confirmed", .bool(outcome.confirmed)))
            return Reply.ok(pairs)
        case .failed(let error):
            localError = localErrorText(error)
        case .noLocalPath(let reason):
            localError = noPathText(reason)
        }
        switch await cloudSet(id, dps) {
        case .value:
            return Reply.ok([("via", .string(Self.cloudSource))])
        case .failed(_, let hint):
            return Reply.failure(localError, hint: hint)
        }
    }

    /// Publishes the dps the way the app does, by dp id.
    private func cloudSet(_ id: String, _ dps: TuyaJSONObject) async -> CloudOutcome<Void> {
        await cloud { try await $0.publishDPS(deviceId: id, dps: dps) }
    }
}
