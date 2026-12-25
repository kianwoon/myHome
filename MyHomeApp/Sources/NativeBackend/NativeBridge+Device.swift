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
        // No LAN address: the LAN path has failed before it starts, and the cloud still gets its turn (as in `set`).
        var localError = texts(.noKnownIP)
        if device.ip != nil {
            if exchange.shouldSkipLocal(id), case .served(let dps, let via) = await cloudStatus(device) {
                return Reply.ok([("dps", .object(dps)), ("via", .string(via))])
            }
            switch await exchange.status(id: id) {
            case .ok(let dps):
                return Reply.ok([("dps", .object(BridgeJSON.jsonObject(dps)))])
            case .failed(let error):
                localError = localErrorText(error)
            case .noLocalPath(let reason):
                localError = noPathText(reason)
            }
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

    /// Every reply of `set` (success or failure) also says which paths it tried and how each ended
    /// (`attempts`: `[{path, result}]` in the order tried), so the app can say "Done", "Sent, not
    /// confirmed" or "Didn't respond, tried ..." honestly. A path that was not tried is not listed.
    ///
    /// `deadline` is when the caller stops waiting: no path is started after it (a path already
    /// running is not cut short, so a write may still land after the caller gave up).
    func handleSet(_ id: String, dps: TuyaJSON?, deadline: Date? = nil) async -> TuyaJSONObject {
        var attempts: [SetAttempt] = []
        var reply = await performSet(id, dps: dps, deadline: deadline, attempts: &attempts)
        reply[Self.setAttemptsKey] = .array(attempts.map(\.json))
        return reply
    }

    /// The request key of the time (seconds since 1970) after which a `set` starts no new path.
    public static let setDeadlineKey = "deadline"

    static func setDeadline(_ value: TuyaJSON?) -> Date? {
        switch value {
        case .double(let seconds): return Date(timeIntervalSince1970: seconds)
        case .int(let seconds): return Date(timeIntervalSince1970: Double(seconds))
        default: return nil
        }
    }

    private func performSet(_ id: String, dps: TuyaJSON?, deadline: Date?, attempts: inout [SetAttempt]) async -> TuyaJSONObject {
        guard let device = entry(id) else { return Reply.failure(texts(.unknownDevice)) }
        func pastDeadline() -> Bool { deadline.map { Date() >= $0 } ?? false }
        // Bluetooth first when the device is nearby; it needs no LAN address, so it runs before that check.
        if let requested = dps?.objectValue, !requested.isEmpty, !pastDeadline() {
            switch await bluetoothSet(device, requested) {
            case .confirmed(let served):
                attempts.append(SetAttempt(path: Self.pathBluetooth, result: Self.resultConfirmed))
                return served
            case .notConfirmed: attempts.append(SetAttempt(path: Self.pathBluetooth, result: Self.resultNotConfirmed))
            case .failed: attempts.append(SetAttempt(path: Self.pathBluetooth, result: Self.resultFailed))
            case .notTried: break
            }
        }
        guard let dps = dps?.objectValue, !dps.isEmpty, let local = BridgeJSON.localDPS(dps) else {
            return Reply.failure(texts(.dpsRequired))
        }
        let started = Date()
        let hasIP = device.ip != nil
        if hasIP, exchange.shouldSkipLocal(id), !pastDeadline() {
            let first = await cloudSet(device, dps)
            if case .served(let reply, let via) = first, reply["ok"] != .bool(false) {
                attempts.append(SetAttempt(path: Self.pathCloud, result: Self.resultNotConfirmed))
                logSet(id, path: "cloud-first via=\(via)", ok: true, echo: reply["dps"] != nil, started: started)
                return reply
            }
            attempts.append(SetAttempt(path: Self.pathCloud, result: Self.resultFailed))
        }
        var localError = texts(.setFailed)
        if !hasIP {
            // No LAN address: the LAN path failed before it started, and the cloud still gets its turn.
            attempts.append(SetAttempt(path: Self.pathLAN, result: Self.resultFailed))
            localError = texts(.noKnownIP)
        } else {
            if pastDeadline() { return Reply.failure(localError) }
            switch await exchange.set(id: id, dps: local) {
            case .ok(let outcome):
                logSet(id, path: "local confirmed=\(outcome.confirmed)", ok: true, echo: outcome.dps != nil, started: started)
                attempts.append(SetAttempt(path: Self.pathLAN, result: outcome.confirmed ? Self.resultConfirmed : Self.resultNotConfirmed))
                var pairs: [(String, TuyaJSON)] = []
                if let echoed = outcome.dps { pairs.append(("dps", .object(BridgeJSON.jsonObject(echoed)))) }
                pairs.append(("confirmed", .bool(outcome.confirmed)))
                return Reply.ok(pairs)
            case .failed(let error):
                attempts.append(SetAttempt(path: Self.pathLAN, result: Self.resultFailed))
                localError = localErrorText(error)
            case .noLocalPath(let reason):
                localError = noPathText(reason)
            }
        }
        if pastDeadline() { return Reply.failure(localError) }
        logSet(id, path: "local failed (\(localError)), trying cloud", ok: false, echo: false, started: started)
        switch await cloudSet(device, dps) {
        case .served(var reply, let via):
            let accepted = reply["ok"] != .bool(false)
            // A cloud publish that was accepted only says the cloud has it: the device has not
            // reported it yet, so it is never "confirmed" here.
            attempts.append(SetAttempt(path: Self.pathCloud, result: accepted ? Self.resultNotConfirmed : Self.resultFailed))
            logSet(id, path: "cloud via=\(via)", ok: accepted, echo: reply["dps"] != nil, started: started)
            if !accepted {
                // Nothing went upstream: the LOCAL error decides whether the
                // outcome is unknown (timeout) or a rejection, so it leads.
                reply["error"] = .string(localError + " (" + (reply["error"]?.stringValue ?? "") + ")")
            }
            return reply
        case .missed(let hint):
            attempts.append(SetAttempt(path: Self.pathCloud, result: Self.resultFailed))
            logSet(id, path: "cloud missed", ok: false, echo: false, started: started)
            return Reply.failure(localError, hint: hint)
        }
    }

    // MARK: - set attempts

    /// The reply key of the paths a set tried.
    public static let setAttemptsKey = "attempts"
    public static let attemptPathKey = "path"
    public static let attemptResultKey = "result"
    /// Path names in `attempts`.
    public static let pathLAN = "lan"
    public static let pathCloud = "cloud"
    public static let pathBluetooth = "bluetooth"
    /// Result names in `attempts`: the device confirmed; the write went out but nothing confirmed it;
    /// nothing reached the device.
    public static let resultConfirmed = "confirmed"
    public static let resultNotConfirmed = "notConfirmed"
    public static let resultFailed = "failed"

    struct SetAttempt {
        let path: String
        let result: String

        var json: TuyaJSON {
            .object(TuyaJSONObject([(NativeBridge.attemptPathKey, .string(path)),
                                    (NativeBridge.attemptResultKey, .string(result))]))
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
