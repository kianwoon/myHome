import Foundation
import TuyaCloud
import TuyaLocal

/// status and set: the local exchange first, then the cloud, with the bridge's
/// reply rules (bridge.py handle_status :521, handle_set :596).
///
/// `set` tries Bluetooth LE before all of that when the device was heard nearby
/// (`tuyaBLE` in the backend config; see NativeBridge+Bluetooth.swift): the reply
/// is `ok` with `dps`, `confirmed: true` and `via: "bluetooth"`. Any Bluetooth
/// failure continues with the order below, unchanged. Status never uses it.
///
/// A local failure falls back to the cloud (IoT Core, then the App API; see
/// `remote`), but when the cloud cannot answer either, the reply carries the
/// ORIGINAL local error. A cloud success adds `via`. A device whose local
/// server is wedged (a recent 914) goes cloud-first, with backoff, and a cloud
/// miss falls through to local.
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
        if exchange.shouldSkipLocal(id), case .served(let dps, let via) = await cloudStatus(device) {
            return Reply.ok([("dps", .object(dps)), ("via", .string(via))])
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
        switch await cloudStatus(device) {
        case .served(let dps, let via):
            return Reply.ok([("dps", .object(dps)), ("via", .string(via))])
        case .missed(let hint):
            return Reply.failure(localError, hint: hint)
        }
    }

    /// What a cloud attempt for status / set came to: an answer and the path
    /// that gave it, or a miss with the sign-in hint when there is one.
    enum CloudServed<Value> {
        case served(Value, via: String)
        case missed(hint: String?)
    }

    /// dps keyed by dp id (bridge.py cloud_status_dps): IoT Core `getstatus`
    /// re-keyed through the device's `codes`, or the App API detail call.
    private func cloudStatus(_ device: RosterEntry) async -> CloudServed<TuyaJSONObject> {
        guard let id = device.id else { return .missed(hint: nil) }
        let codes = device.raw["codes"]?.objectValue
        let outcome = await remote(
            iot: { await self.iotStatus($0, id: id, codes: codes) },
            appAPI: { try await $0.deviceStatus(deviceId: id) })
        switch outcome {
        case .value(let dps, let via): return .served(dps, via: via)
        case .failed(let failure): return .missed(hint: failure.hint)
        }
    }

    // MARK: - set

    func handleSet(_ id: String, dps: TuyaJSON?) async -> TuyaJSONObject {
        guard let device = entry(id) else { return Reply.failure(texts(.unknownDevice)) }
        // Bluetooth first when the device is nearby; it needs no LAN address, so it runs before that check.
        if let requested = dps?.objectValue, !requested.isEmpty, let served = await bluetoothSet(device, requested) {
            return served
        }
        guard device.ip != nil else { return Reply.failure(texts(.noKnownIP)) }
        guard let dps = dps?.objectValue, !dps.isEmpty, let local = BridgeJSON.localDPS(dps) else {
            return Reply.failure(texts(.dpsRequired))
        }
        let started = Date()
        if exchange.shouldSkipLocal(id), case .served(let reply, let via) = await cloudSet(device, dps),
           reply["ok"] != .bool(false) {
            logSet(id, path: "cloud-first via=\(via)", ok: true, echo: reply["dps"] != nil, started: started)
            return reply
        }
        var localError = texts(.setFailed)
        switch await exchange.set(id: id, dps: local) {
        case .ok(let outcome):
            logSet(id, path: "local confirmed=\(outcome.confirmed)", ok: true, echo: outcome.dps != nil, started: started)
            var pairs: [(String, TuyaJSON)] = []
            if let echoed = outcome.dps { pairs.append(("dps", .object(BridgeJSON.jsonObject(echoed)))) }
            pairs.append(("confirmed", .bool(outcome.confirmed)))
            return Reply.ok(pairs)
        case .failed(let error):
            localError = localErrorText(error)
        case .noLocalPath(let reason):
            localError = noPathText(reason)
        }
        logSet(id, path: "local failed (\(localError)), trying cloud", ok: false, echo: false, started: started)
        switch await cloudSet(device, dps) {
        case .served(var reply, let via):
            logSet(id, path: "cloud via=\(via)", ok: reply["ok"] != .bool(false), echo: reply["dps"] != nil, started: started)
            if reply["ok"] == .bool(false) {
                // Nothing went upstream: the LOCAL error decides whether the
                // outcome is unknown (timeout) or a rejection, so it leads.
                reply["error"] = .string(localError + " (" + (reply["error"]?.stringValue ?? "") + ")")
            }
            return reply
        case .missed(let hint):
            logSet(id, path: "cloud missed", ok: false, echo: false, started: started)
            return Reply.failure(localError, hint: hint)
        }
    }

    /// One line per set stage: which path answered, whether the device echoed
    /// dps, and the time since the set began. Never dps values or keys.
    private func logSet(_ id: String, path: String, ok: Bool, echo: Bool, started: Date) {
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        NativeBackendLog.set.notice("bridge set id=\(id, privacy: .public) path=\(path, privacy: .public) ok=\(ok, privacy: .public) echo=\(echo, privacy: .public) took=\(elapsed, privacy: .public)ms")
    }

    /// bridge.py cloud_set_dps: only the dps the `codes` map can name travel to
    /// IoT Core; unmappable ones are reported, never silently dropped. With none
    /// mappable the reply is a failure and nothing is sent anywhere. The App API
    /// fallback publishes every dp by id.
    private func cloudSet(_ device: RosterEntry, _ dps: TuyaJSONObject) async -> CloudServed<TuyaJSONObject> {
        guard let id = device.id else { return .missed(hint: nil) }
        var codeByDP: [String: String] = [:]
        for member in device.raw["codes"]?.objectValue?.members ?? [] {
            codeByDP[member.value.scalarText ?? ""] = member.key
        }
        var commands: [(code: String, value: TuyaJSON)] = []
        var missing: [String] = []
        for member in dps.members {
            if let code = codeByDP[member.key] { commands.append((code, member.value)) } else { missing.append(member.key) }
        }
        let noCode = texts(.noCloudCode) + missing.joined(separator: ", ")
        guard !commands.isEmpty else { return .served(Reply.failure(noCode), via: Self.iotSource) }
        let outcome = await remote(
            iot: { await self.iotSet($0, id: id, commands: commands) },
            appAPI: { account -> TuyaJSONObject? in
                try await account.publishDPS(deviceId: id, dps: dps)
                return nil
            })
        switch outcome {
        case .failed(let failure):
            return .missed(hint: failure.hint)
        case .value(let echo, let via):
            var pairs: [(String, TuyaJSON)] = [("via", .string(via))]
            if let echo = echo { pairs.append(("dps", .object(echo))) }
            if !missing.isEmpty { pairs.append(("error", .string(noCode))) }
            return .served(Reply.ok(pairs), via: via)
        }
    }
}
