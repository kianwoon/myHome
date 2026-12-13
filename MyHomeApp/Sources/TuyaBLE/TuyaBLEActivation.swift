import Foundation

// BLE activation of an UNBOUND Wi-Fi + BLE (deviceType 404, protocol 4, Security V2) Tuya device,
// the "PlugPlay" path of docs/tuya-ble-activation.md, in three stages that the caller starts one
// at a time (nothing advances by itself), after an optional stage 0:
//   release    for a device that still holds a stale binding (advert bound bit set): the cloud's reset key,
//              then one code-20 frame (docs/tuya-ble-activation-silence.md, "Release stage"). Check again after.
//   check      cloud token + auth key, DEVICE_INFO under flag 11, disconnect. Nothing is written to the device.
//   addToHome  DEVICE_INFO, PAIR with zero keys (flag 12), code 26, cloud activate (+ meta save).
//   sendKeys   code 27 (the cloud's keys, chunked), cloud device fetch, then a normal flags-14/15 login.
// The log never holds key material (see TuyaBLEActivationLog).

public enum TuyaBLEActivationStep: String, CaseIterable, Sendable {
    case token, authKey, find, connect, deviceInfo, pair, wifiInfo, activate, saveMeta
    case storeKeys, sendKeys, fetchDevice, verify, cleanup
    /// Stage 0 (release): the cloud's reset key, then the code-20 frame.
    case resetKey, release
}

/// What the release stage learned. Only a failure to find, connect or write throws instead.
public enum TuyaBLEReleaseOutcome: Equatable, Sendable {
    /// The device answered code 20 with status 0.
    case confirmed
    /// The device answered code 20 with another status: nothing was released.
    case refused(UInt8)
    /// The frame was written but no readable answer came (silence, a disconnect, a reply that would
    /// not open). The SDK counts the write as success and so does this.
    case sent(String)
}

public enum TuyaBLEActivationStatus: Equatable, Sendable {
    case started
    case done(String?)
    case failed(String)
}

public struct TuyaBLEActivationEvent: Equatable, Sendable {
    public let step: TuyaBLEActivationStep
    public let status: TuyaBLEActivationStatus
}

public enum TuyaBLEActivationError: Error, Equatable, Sendable {
    /// A gate refused to go on (nothing past it was done).
    case refused(TuyaBLEActivationRefusal)
    /// A stage was asked for out of order.
    case wrongOrder(String)
    /// A step failed; `reason` is a scrubbed description.
    case failed(step: String, reason: String)
    /// The cloud says this product needs the Wi-Fi path.
    case relyCloud
    /// The device rejected a code-27 chunk (status 2 or 3): nothing was delivered.
    case chunkRejected(UInt8)
    /// Something went wrong during or after code 27: the device may or may not hold the keys.
    case keysAmbiguous(String)
}

/// Why the record was not removed.
public enum TuyaBLERemovalSkip: String, Sendable {
    case noRecord, keysDelivered, keysMayBeOnDevice, alreadyRemoved, wifiActivated
}

/// The result of stage 1.
public struct TuyaBLEActivationCheck: Equatable, Sendable {
    /// False when the DEVICE_INFO reply could not be opened with the cloud key.
    public let decryptOK: Bool
    public let info: TuyaBLEActivationInfo?

    public var refusal: TuyaBLEActivationRefusal? {
        if !decryptOK { return .decryptFailed }
        guard let info else { return .malformedInfo }
        return info.refusal
    }
    public var canAdd: Bool { refusal == nil }

    /// The diagnostics summary (no secrets).
    public var summaryLines: [String] {
        var lines = ["decrypt ok: \(decryptOK)"]
        lines += info?.summaryLines ?? []
        lines.append("stage 2 allowed: \(canAdd)" + (refusal.map { " (refused: \($0.rawValue))" } ?? ""))
        return lines
    }
}

private final class WrittenFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

public actor TuyaBLEActivator {
    public enum Phase: String, Sendable { case idle, checked, added, keysSent, verified }
    /// The release calls name no MAC: the advert's MAC mode is not decoded, and the SDK sends the uuid in that case too.
    static let noMac = ""

    private let target: TuyaBLEActivationTarget
    private let homeID: String
    private let cloud: TuyaBLEActivationCloud
    private let keyStore: TuyaBLEActivationKeyStore
    private let transport: TuyaBLETransport
    private let config: TuyaBLEActivationConfig
    private let log: TuyaBLEActivationLog
    private let onEvent: @Sendable (TuyaBLEActivationEvent) -> Void
    private let ivSource: TuyaBLEIVSource
    private let timeZone: @Sendable () -> TimeZone
    private let now: @Sendable () -> Date

    public private(set) var phase: Phase = .idle
    public private(set) var lastCheck: TuyaBLEActivationCheck?
    private var link: TuyaBLEActivationLink?
    private var peripheralID: String?
    private var created: TuyaBLEActivateResult?
    private var wifi: TuyaBLEWifiDevInfo?
    /// The srand of the live link's DEVICE_INFO (a secret; it keys flags 12 and 15).
    private var currentSrand: [UInt8] = []
    private var acked = false
    private var ambiguous = false
    private var removed = false

    public init(target: TuyaBLEActivationTarget, homeID: String, cloud: TuyaBLEActivationCloud,
                keyStore: TuyaBLEActivationKeyStore, transport: TuyaBLETransport, config: TuyaBLEActivationConfig,
                log: TuyaBLEActivationLog = TuyaBLEActivationLog(),
                onEvent: @escaping @Sendable (TuyaBLEActivationEvent) -> Void = { _ in },
                ivSource: @escaping TuyaBLEIVSource = TuyaBLEIV.random,
                timeZone: @escaping @Sendable () -> TimeZone = { TimeZone.current },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.target = target
        self.homeID = homeID
        self.cloud = cloud
        self.keyStore = keyStore
        self.transport = transport
        self.config = config
        self.log = log
        self.onEvent = onEvent
        self.ivSource = ivSource
        self.timeZone = timeZone
        self.now = now
    }

    public nonisolated var logText: String { log.text }

    /// True while the cloud holds a record that no key delivery has completed for, and that may
    /// still be removed (never after code 27 may have reached the device).
    public var hasRemovableRecord: Bool { removalSkip == nil }
    /// The device id the cloud issued, once stage 2 created it.
    public var devID: String? { created?.devID }
    public var keysDelivered: Bool { acked }
    /// True once the cloud record was removed: this activator is spent (start a new one).
    public var recordRemoved: Bool { removed }
    /// True when stage 3 failed in a way that leaves it unknown whether the device holds the keys.
    public var keysAmbiguous: Bool { ambiguous }

    // MARK: - Stage 0

    /// Releases a device that still holds a stale or foreign binding, as the Tuya SDK's
    /// `ResetDeviceManager` does before it activates one: the cloud's reset key (or, without Security V2,
    /// its auth key), then one code-20 frame with an empty payload. Needs a fresh Check afterwards.
    public func release() async throws -> TuyaBLEReleaseOutcome {
        guard created == nil, !removed else { throw TuyaBLEActivationError.wrongOrder("release after add") }
        phase = .idle
        lastCheck = nil
        await closeLink()
        let flag = TuyaBLEWire.securityFlagRelease
        log.add("== stage 0: release (uuid length \(target.uuid.count), advert v2 supported: \(String(describing: target.securityV2Supported)), enabled: \(String(describing: target.securityV2Enabled)), flag \(flag), product bytes \(target.productIDRaw?.count ?? 0))")
        do {
            // The SDK releases without Security V2 under flag 1 with another cloud call (not implemented).
            guard target.securityV2Supported == true, target.securityV2Enabled == true else {
                throw TuyaBLEActivationError.failed(
                    step: TuyaBLEActivationStep.resetKey.rawValue,
                    reason: "release needs Security V2 supported and enabled in the advert; the other SDK path is not implemented")
            }
            let keys = try await releaseKeys(flag: flag)
            let id = try await step(.find) { try await findPeripheral() }
            peripheralID = id
            let raw = try await step(.connect) {
                try await transport.connect(id, timeout: config.connectTimeoutSeconds, protocolVersion: TuyaBLEWire.protocolVersion4)
            }
            let handshake = TuyaBLEHandshake(
                deviceInfoMarker: TuyaBLEWire.releaseHeaderVersion << TuyaBLEWire.headerMarkerVersionShift)
            let active = TuyaBLEActivationLink(link: raw, keys: keys, handshake: handshake, ivSource: ivSource,
                                               responseTimeout: config.responseTimeoutSeconds)
            let traceLog = log
            await active.setTrace { traceLog.add($0) }
            await active.start()
            link = active
            let outcome = try await sendRelease(active, flag: flag)
            await closeLink()
            return outcome
        } catch {
            await closeLink()
            throw error
        }
    }

    /// The cloud key and IV of the release frame (secrets, registered with the log).
    private func releaseKeys(flag: UInt8) async throws -> TuyaBLEKeys {
        try await step(.resetKey) {
            guard let product = target.productIDRaw, !product.isEmpty else {
                throw TuyaBLEActivationError.failed(step: TuyaBLEActivationStep.resetKey.rawValue,
                                                    reason: "no product bytes in the advert")
            }
            let productHex = TuyaBLEActivationFrames.hex(product).uppercased()
            await logBindStatus(productHex: productHex)
            log.add("api \(cloud.apiLabel(.resetKey))")
            let auth = try await cloud.resetKey(uuid: target.uuid, mac: Self.noMac, encryptedValue: productHex)
            log.register(secret: auth.keyHex)
            log.register(secret: auth.ivHex)
            guard let key = TuyaBLEActivationFrames.hexDecode(auth.keyHex),
                  let iv = TuyaBLEActivationFrames.hexDecode(auth.ivHex) else {
                throw TuyaBLEActivationError.failed(step: TuyaBLEActivationStep.resetKey.rawValue, reason: "key is not hex")
            }
            log.register(secret: key)
            log.register(secret: iv)
            log.add("resetKey: key \(key.count) bytes, iv \(iv.count) bytes")
            return try TuyaBLEKeys(releaseKey: key, iv: iv, flag: flag)
        }
    }

    /// The SDK asks the cloud whether it holds a binding before it releases; here the answer is only logged.
    private func logBindStatus(productHex: String) async {
        do {
            log.add("api \(cloud.apiLabel(.bindStatus))")
            let bound = try await cloud.bindStatus(uuid: target.uuid, mac: Self.noMac, encryptValue: productHex)
            log.add("bindStatus: \(bound.map { "cloud holds a binding: \($0)" } ?? "not configured")")
        } catch {
            log.add("bindStatus: failed \(describe(error)) (ignored)")
        }
    }

    /// One code-20 frame. Written is success (as the SDK has it); a readable answer refines it.
    private func sendRelease(_ active: TuyaBLEActivationLink, flag: UInt8) async throws -> TuyaBLEReleaseOutcome {
        try await step(.release) {
            let written = WrittenFlag()
            log.add("ble RELEASE code \(TuyaBLECode.release.rawValue) flag \(flag), empty payload, header version \(TuyaBLEWire.releaseHeaderVersion)")
            let outcome: TuyaBLEReleaseOutcome
            do {
                let reply = try await active.request(.release, [], onWritten: { written.set() })
                if let status = reply.payload.first {
                    outcome = status == 0 ? .confirmed : .refused(status)
                } else {
                    outcome = .sent("reply without a status byte")
                }
            } catch {
                if error is CancellationError || !written.isSet { throw error }
                outcome = .sent(describe(error))
            }
            log.add("release: \(outcome)")
            return outcome
        }
    }

    // MARK: - Stage 1

    /// Token, auth key, connect, DEVICE_INFO under flag 11, disconnect. Writes nothing else to the device.
    public func check() async throws -> TuyaBLEActivationCheck {
        guard created == nil else { throw TuyaBLEActivationError.wrongOrder("check after add") }
        log.add("== stage 1: check (uuid length \(target.uuid.count), advert v2 supported: \(String(describing: target.securityV2Supported)))")
        _ = try await createToken()
        let result: TuyaBLEActivationCheck
        do {
            let (_, info) = try await openLink()
            result = TuyaBLEActivationCheck(decryptOK: true, info: info)
        } catch TuyaBLEActivationError.refused(.decryptFailed) {
            result = TuyaBLEActivationCheck(decryptOK: false, info: nil)
        } catch {
            await closeLink()
            throw error
        }
        await closeLink()
        for line in result.summaryLines { log.add("check: " + line) }
        lastCheck = result
        if result.canAdd { phase = .checked }
        return result
    }

    // MARK: - Stage 2

    /// DEVICE_INFO again (a fresh srand), PAIR with zero keys, code 26, cloud activate, meta save.
    /// Any failure after the cloud record exists removes it (best effort) before it is reported.
    public func addToHome() async throws {
        guard created == nil, !removed else { throw TuyaBLEActivationError.wrongOrder("add") }
        log.add("== stage 2: add to home")
        do {
            let token = try await createToken()
            let (active, info) = try await openLink()
            if let refusal = info.refusal {
                log.add("add: refused, \(refusal.rawValue)")
                throw TuyaBLEActivationError.refused(refusal)
            }
            try await pair(active, info: info)
            let wifiInfo = try await fetchWifiInfo(active)
            wifi = wifiInfo
            try await activateInCloud(info: info, wifi: wifiInfo, token: token)
            try await saveMetaIfNeeded()
            phase = .added
        } catch {
            await closeLink()
            await removeRecordIfAllowed(because: "stage 2 failed")
            throw error
        }
    }

    // MARK: - Stage 3

    /// Code 27 (unless the device was already activated over Wi-Fi), then fetch the device and log in normally.
    public func sendKeys() async throws {
        guard let created, !removed, phase == .added || phase == .keysSent || ambiguous else {
            throw TuyaBLEActivationError.wrongOrder("send keys")
        }
        log.add("== stage 3: send keys")
        if ambiguous {
            log.add("sendKeys: a delivery may already have happened; not sending again, verifying instead")
        } else if created.resultCode == config.wifiActiveResultCode {
            log.add("sendKeys: resultCode \(created.resultCode): the device was already activated, no keys sent")
            acked = true
        } else if !acked {
            try await deliverKeys(created)
        }
        phase = .keysSent
        try await verify()
    }

    /// Fetches the device from the cloud and logs in with flags 14/15. Safe to repeat; after an
    /// ambiguous delivery a successful login is what shows the device holds the keys.
    public func verify() async throws {
        guard let created, acked || ambiguous else { throw TuyaBLEActivationError.wrongOrder("verify") }
        log.add("== verify")
        let fetched = try await step(.fetchDevice) { () -> TuyaBLEFetchedDevice in
            log.add("api \(cloud.apiLabel(.fetchDevice))")
            let device = try await cloud.fetchDevice(devID: created.devID)
            log.register(secret: device.localKey)
            if let secKey = device.secKey { log.register(secret: secKey) }
            log.add("fetchDevice: localKey length \(device.localKey.utf8.count), secKey length \(device.secKey?.utf8.count ?? 0)")
            return device
        }
        let secKey = fetched.secKey ?? created.secKey
        let credentials = TuyaBLECredentials(deviceID: created.devID, localKey: fetched.localKey,
                                             uuid: target.uuid, secKey: secKey)
        log.add("verify: cloud keys equal the activation keys: \(fetched.localKey == created.localKey && secKey == created.secKey)")
        await closeLink()
        try await step(.verify) {
            let session = try await TuyaBLESession.connect(
                credentials: credentials, transport: transport, config: config.sessionConfig(ivSource: ivSource),
                peripheralID: peripheralID ?? target.peripheralID, protocolVersion: TuyaBLEWire.protocolVersion4)
            let info = await session.deviceInfo
            await session.disconnect()
            log.add("verify: normal login (flags 14/15) succeeded, device reports bound: \(String(describing: info?.bound))")
        }
        acked = true
        ambiguous = false
        phase = .verified
    }

    // MARK: - Abort and cleanup

    /// Drops the radio link (a running request then fails). A stage's own failure handling decides
    /// about the cloud record.
    public func abort() async {
        log.add("abort requested")
        await closeLink()
    }

    /// Removes the cloud record when that is allowed; returns what happened.
    @discardableResult
    public func removeRecord() async -> String {
        if let skip = removalSkip {
            log.add("cleanup: skipped, \(skip.rawValue)")
            return "not removed: \(skip.rawValue)"
        }
        return await removeRecordIfAllowed(because: "requested") ?? TuyaBLERemovalSkip.noRecord.rawValue
    }

    /// Why the record may not be removed, nil when it may. A record is removable when the cloud issued
    /// a device id and no key delivery succeeded or may have reached the device.
    private var removalSkip: TuyaBLERemovalSkip? {
        guard let created, !created.devID.isEmpty else { return .noRecord }
        if removed { return .alreadyRemoved }
        if acked { return .keysDelivered }
        if ambiguous { return .keysMayBeOnDevice }
        if created.resultCode == config.wifiActiveResultCode { return .wifiActivated }
        return nil
    }

    @discardableResult
    private func removeRecordIfAllowed(because reason: String) async -> String? {
        guard removalSkip == nil, let record = created else { return nil }
        emit(.cleanup, .started)
        log.add("cleanup: \(reason); api \(cloud.apiLabel(.remove))")
        let cloud = self.cloud
        let devID = record.devID
        let outcome: String
        do {
            // Detached: this must still run when the stage's own task was cancelled.
            try await Task.detached { try await cloud.remove(devID: devID) }.value
            removed = true
            keyStore.discard(devID: devID)
            outcome = "removed"
            emit(.cleanup, .done(nil))
        } catch {
            outcome = "remove failed: \(describe(error))"
            emit(.cleanup, .failed(outcome))
        }
        log.add("cleanup: \(outcome)")
        return outcome
    }

    // MARK: - Steps

    private func createToken() async throws -> String {
        try await step(.token) {
            let zone = config.timeZoneText(timeZone(), at: now())
            log.add("api \(cloud.apiLabel(.createToken)) (timeZone \(zone))")
            let token = try await cloud.createToken(homeID: homeID, timeZone: zone)
            log.register(secret: token)
            log.register(secret: config.activationToken(token))
            log.add("createToken: token length \(token.count)")
            return token
        }
    }

    /// Cloud auth key, find, connect, DEVICE_INFO under flag 11. Leaves the link open (flag-12 keys derived).
    private func openLink() async throws -> (TuyaBLEActivationLink, TuyaBLEActivationInfo) {
        await closeLink()
        let keys: TuyaBLEKeys = try await step(.authKey) {
            log.add("api \(cloud.apiLabel(.authKey))")
            let auth = try await cloud.authKey(uuid: target.uuid)
            log.register(secret: auth.keyHex)
            log.register(secret: auth.ivHex)
            guard let key = TuyaBLEActivationFrames.hexDecode(auth.keyHex),
                  let iv = TuyaBLEActivationFrames.hexDecode(auth.ivHex) else {
                throw TuyaBLEActivationError.failed(step: TuyaBLEActivationStep.authKey.rawValue, reason: "key is not hex")
            }
            log.register(secret: key)
            log.register(secret: iv)
            log.add("authKey: key \(key.count) bytes, iv \(iv.count) bytes")
            return try TuyaBLEKeys(activationKey: key, fixedIV: iv)
        }
        let id = try await step(.find) { try await findPeripheral() }
        peripheralID = id
        let raw = try await step(.connect) {
            try await transport.connect(id, timeout: config.connectTimeoutSeconds, protocolVersion: TuyaBLEWire.protocolVersion4)
        }
        let handshake = config.handshake
        let active = TuyaBLEActivationLink(link: raw, keys: keys, handshake: handshake, ivSource: ivSource,
                                           responseTimeout: config.responseTimeoutSeconds)
        let traceLog = log
        await active.setTrace { traceLog.add($0) }
        await active.start()
        link = active
        do {
            let info = try await step(.deviceInfo) { () -> TuyaBLEActivationInfo in
                log.add("ble DEVICE_INFO code 0 flag \(TuyaBLEWire.securityFlagActivationInfo), marker \(handshake.deviceInfoMarker), capacity \(handshake.deviceInfoCapacity)")
                let reply: TuyaBLEMessage
                do {
                    reply = try await active.request(.deviceInfo, handshake.deviceInfoPayload)
                } catch let error as TuyaBLEError where Self.isDecryptFailure(error) {
                    log.add("deviceInfo: the reply could not be opened with the cloud key (\(error))")
                    throw TuyaBLEActivationError.refused(.decryptFailed)
                }
                guard reply.code == .deviceInfo else { throw TuyaBLEError.deviceInfoInvalid }
                let parsed = try TuyaBLEActivationInfo(payload: reply.payload)
                log.register(secret: parsed.srand)
                log.register(secret: parsed.authKey)
                for line in parsed.summaryLines { log.add("deviceInfo: " + line) }
                return parsed
            }
            await active.beginSession(srand: info.srand, protocolVersion: info.protocolMajor)
            currentSrand = info.srand
            return (active, info)
        } catch {
            await closeLink()
            throw error
        }
    }

    private func pair(_ active: TuyaBLEActivationLink, info: TuyaBLEActivationInfo) async throws {
        try await step(.pair) {
            let layout = config.pairLayout
            let payload = try TuyaBLEActivationFrames.pairPayload(uuid: target.uuid, layout: layout)
            log.add("ble PAIR code 1 flag \(TuyaBLEWire.securityFlagActivationSession), zero keys, marker \(layout.marker), trailer \(layout.trailer.count) bytes, payload \(payload.count) bytes")
            let reply = try await active.request(.pair, payload)
            guard reply.payload.count == 1 else { throw TuyaBLEError.badFrame("pair reply") }
            log.add("pair: reply result \(reply.payload[0])")
            guard TuyaBLEActivationWire.pairOKResults.contains(reply.payload[0]) else {
                throw TuyaBLEError.pairRejected(reply.payload[0])
            }
            log.add("pair: the post-pair expand-info exchange is not implemented (capability bits are logged, not decoded)")
        }
    }

    private func fetchWifiInfo(_ active: TuyaBLEActivationLink) async throws -> TuyaBLEWifiDevInfo {
        try await step(.wifiInfo) {
            log.add("ble FETCH_WIFI_INFO code \(TuyaBLECode.fetchWifiInfo.rawValue)")
            let reply = try await active.request(.fetchWifiInfo, [])
            let parsed = try TuyaBLEWifiDevInfo(payload: reply.payload)
            log.add("wifiInfo: payload \(reply.payload.count) bytes, protocol \(parsed.protocolVersion), packetMaxSize \(parsed.packetMaxSize), needSchema \(parsed.needSchema), devId present \(!parsed.devID.isEmpty), uuid matches \(parsed.uuid == target.uuid), productKey length \(parsed.productKey.count)")
            return parsed
        }
    }

    private func activateInCloud(info: TuyaBLEActivationInfo, wifi: TuyaBLEWifiDevInfo, token: String) async throws {
        try await step(.activate) {
            let request = TuyaBLEActivationFieldsBuilder.request(info: info, wifi: wifi, token: config.activationToken(token))
            log.register(secret: info.cloudEncryptedAuthKey)
            log.add("api \(cloud.apiLabel(.activate)) (fields \(request.fields.map(\.key).joined(separator: ",")))")
            // Detached: a cancellation while the call is in flight must not leave the cloud with a
            // record this side never hears about (the answer is read, then the stage's cleanup runs).
            let cloud = self.cloud
            let result = try await Task.detached { try await cloud.activate(request) }.value
            log.register(secret: result.localKey)
            log.register(secret: result.secKey)
            log.add("activate: resultCode \(result.resultCode), relyCloud \(result.relyCloud), errorCode \(result.errorCode ?? "none"), devId present \(!result.devID.isEmpty), localKey length \(result.localKey.utf8.count), secKey length \(result.secKey.utf8.count), extra fields \(result.fields.keys.sorted().joined(separator: ","))")
            if let code = result.errorCode, !code.isEmpty {
                // An error answer is not a record this app created (spec step 8: disconnect only).
                throw TuyaBLEActivationError.failed(step: TuyaBLEActivationStep.activate.rawValue, reason: "errorCode \(code)")
            }
            if !result.devID.isEmpty { created = result }
            if result.relyCloud { throw TuyaBLEActivationError.relyCloud }
            guard !result.devID.isEmpty else {
                throw TuyaBLEActivationError.failed(step: TuyaBLEActivationStep.activate.rawValue, reason: "no device id")
            }
        }
    }

    /// The secure-channel flag, when the advert says the firmware implements Security V2.
    private func saveMetaIfNeeded() async throws {
        guard let created else { return }
        guard target.securityV2Supported != false else {
            log.add("saveMeta: skipped, the advert does not announce Security V2")
            return
        }
        try await step(.saveMeta) {
            log.add("api \(cloud.apiLabel(.saveMeta))")
            try await cloud.saveMeta(devID: created.devID)
        }
    }

    private func deliverKeys(_ record: TuyaBLEActivateResult) async throws {
        let active: TuyaBLEActivationLink
        let wifiInfo: TuyaBLEWifiDevInfo
        // The record exists and nothing was sent yet: a failure up to the first chunk keeps the
        // record (a retry is possible; `removeRecord` is explicit).
        if let open = link, await !open.closed, let known = wifi {
            active = open
            wifiInfo = known
        } else {
            log.add("sendKeys: the activation link is gone; reconnecting (a second zero-key PAIR is unproven)")
            let (fresh, info) = try await openLink()
            try await pair(fresh, info: info)
            active = fresh
            wifiInfo = try await fetchWifiInfo(fresh)
            wifi = wifiInfo
        }
        try await step(.storeKeys) {
            do { try keyStore.store(devID: record.devID, localKey: record.localKey, secKey: record.secKey) } catch {
                throw TuyaBLEActivationError.failed(step: TuyaBLEActivationStep.storeKeys.rawValue, reason: "key store")
            }
            log.add("storeKeys: stored before sending")
        }
        let json = TuyaBLEActivationJSON.activateInfo(record, needSchema: wifiInfo.needSchema)
        let chunks = TuyaBLEActivationChunker.chunks(json: json, packetMaxSize: wifiInfo.packetMaxSize, floor: config.packetMaxSizeFloor)
        // As the SDK does before sending: the device may answer the last chunk under flags 14/15.
        await active.prepareBound(localKey: Array(record.localKey.utf8), secKey: Array(record.secKey.utf8),
                                  srand: currentSrand)
        emit(.sendKeys, .started)
        log.add("ble SEND_DEV_ACTIVATE_INFO code \(TuyaBLECode.sendActivateInfo.rawValue): json \(json.count) bytes in \(chunks.count) chunks, packetMaxSize \(wifiInfo.packetMaxSize)")
        for (index, chunk) in chunks.enumerated() {
            let written = WrittenFlag()
            let reply: TuyaBLEMessage
            do {
                reply = try await active.request(.sendActivateInfo, chunk, timeout: config.chunkTimeoutSeconds,
                                                 onWritten: { written.set() })
            } catch {
                ambiguous = true
                let reason = describe(error)
                log.add("sendKeys: chunk \(index + 1)/\(chunks.count), written \(written.isSet), no valid reply: \(reason); the record is kept")
                emit(.sendKeys, .failed(reason))
                throw TuyaBLEActivationError.keysAmbiguous(reason)
            }
            let outcome = TuyaBLEChunkReply(payload: reply.payload)
            log.add("sendKeys: chunk \(index + 1)/\(chunks.count) \(chunk.count) bytes, reply \(outcome)")
            switch outcome {
            case .done:
                acked = true
            case .next where index + 1 < chunks.count:
                continue
            case .rejected(let status):
                // An explicit refusal: nothing was delivered, so the record can go (as the SDK does).
                emit(.sendKeys, .failed("rejected \(status)"))
                await closeLink()
                await removeRecordIfAllowed(because: "chunk rejected with status \(status)")
                throw TuyaBLEActivationError.chunkRejected(status)
            case .next, .malformed:
                ambiguous = true
                emit(.sendKeys, .failed("unexpected reply"))
                throw TuyaBLEActivationError.keysAmbiguous("unexpected chunk reply")
            }
            if acked { break }
        }
        guard acked else {
            ambiguous = true
            throw TuyaBLEActivationError.keysAmbiguous("no final acknowledgement")
        }
        emit(.sendKeys, .done(nil))
    }

    // MARK: - Helpers

    private func findPeripheral() async throws -> String {
        let nanoseconds = try TuyaBLETimeout.nanoseconds(config.findTimeoutSeconds)
        let uuid = target.uuid
        let transport = self.transport
        return try await withThrowingTaskGroup(of: String?.self) { group in
            group.addTask {
                for await report in transport.adverts() {
                    if case .protocol4(let info) = TuyaBLEAdvertDecoder.decode(report.advertisement), info.deviceUUID == uuid {
                        return report.peripheralID
                    }
                }
                return nil
            }
            group.addTask {
                try await Task.sleep(nanoseconds: nanoseconds)
                return nil
            }
            let first = try await group.next() ?? nil
            group.cancelAll()
            guard let id = first else { throw TuyaBLEError.deviceNotFound }
            return id
        }
    }

    private func closeLink() async {
        guard let active = link else { return }
        link = nil
        await active.disconnect()
    }

    static func isDecryptFailure(_ error: TuyaBLEError) -> Bool {
        switch error {
        case .decryptFailed, .crcMismatch, .badFrame, .unsupportedSecurityFlag: return true
        default: return false
        }
    }

    private func describe(_ error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        return log.scrub(String(describing: error))
    }

    private func emit(_ step: TuyaBLEActivationStep, _ status: TuyaBLEActivationStatus) {
        onEvent(TuyaBLEActivationEvent(step: step, status: status))
    }

    /// Runs one step: reports start/finish, logs it, and wraps a foreign error as `.failed`.
    private func step<T>(_ step: TuyaBLEActivationStep, _ body: () async throws -> T) async throws -> T {
        emit(step, .started)
        log.add("step \(step.rawValue): start")
        do {
            let value = try await body()
            emit(step, .done(nil))
            log.add("step \(step.rawValue): ok")
            return value
        } catch let error as TuyaBLEActivationError {
            emit(step, .failed(describe(error)))
            log.add("step \(step.rawValue): failed \(describe(error))")
            throw error
        } catch {
            let reason = describe(error)
            emit(step, .failed(reason))
            log.add("step \(step.rawValue): failed \(reason)")
            throw TuyaBLEActivationError.failed(step: step.rawValue, reason: reason)
        }
    }
}

/// Field names and values of the activation post body (protocol definition).
enum TuyaBLEActivationFieldsBuilder {
    static func request(info: TuyaBLEActivationInfo, wifi: TuyaBLEWifiDevInfo, token: String) -> TuyaBLEActivateRequest {
        typealias Field = TuyaBLEActivateField
        var options: [(String, String)] = []
        if !wifi.needSchema { options.append(("ignoreSchema", "true")) }
        options += [("isFK", wifi.isFK ? "true" : "false"), ("otaChannel", String(wifi.optionsOTAChannel)),
                    ("udf", TuyaBLEActivationJSON.quote(wifi.udf))]
        let module: [(String, String)] = [("softVer", TuyaBLEActivationJSON.quote(wifi.moduleSoftVersion)),
                                          ("otaChannel", String(wifi.moduleOTAChannel)),
                                          ("online", wifi.moduleOnline ? "true" : "false")]
        return TuyaBLEActivateRequest(fields: [
            Field(key: "uuid", value: .string(wifi.uuid)),
            Field(key: "devId", value: .string(wifi.devID)),
            Field(key: "encryptedAuthKey", value: .string(info.cloudEncryptedAuthKey)),
            Field(key: "productKey", value: .string(wifi.productKey)),
            Field(key: "softVer", value: .string(wifi.softVersion)),
            Field(key: "protocolVer", value: .string(wifi.protocolVersion)),
            Field(key: "baselineVer", value: .string(wifi.baselineVersion)),
            Field(key: "cadVer", value: .string(wifi.cadVersion)),
            Field(key: "cdVer", value: .string(wifi.cdVersion)),
            Field(key: "token", value: .string(token)),
            Field(key: "firmwareKey", value: .string(wifi.firmwareKey)),
            Field(key: "devAttribute", value: .int(Int(wifi.devAttribute))),
            Field(key: "options", value: .string(TuyaBLEActivationJSON.object(options))),
            Field(key: "modules", value: .string("[" + TuyaBLEActivationJSON.object(module) + "]"))
        ])
    }
}
