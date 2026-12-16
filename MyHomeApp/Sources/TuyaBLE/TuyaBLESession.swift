import Foundation

// Session layer: login (DEVICE_INFO -> session key), PAIR, DEVICE_STATUS, SEND_DPS and
// DP reports, over a TuyaBLETransport. Flow follows ha_tuya_ble (MIT). Protocol 3, and
// protocol 4 (FD50) with Security V2 (see TuyaBLEProtocol4.swift).
// No CoreBluetooth here: the transport is injected.

public actor TuyaBLESession: CustomReflectable {
    /// The session holds the credentials and derived keys: `dump` shows nothing of it.
    nonisolated public var customMirror: Mirror { Mirror(self, children: [Mirror.Child](), displayStyle: .class) }

    private let credentials: TuyaBLECredentials
    /// Short device tag for log lines (see `TuyaBLELog.tag`).
    private let tag: String
    private let link: TuyaBLELink
    private let config: TuyaBLEConfig
    private var keys: TuyaBLEKeys
    private var reassembler = TuyaBLEReassembler()
    private var nextSeq: UInt32 = 1
    private var headerVersion: UInt8
    /// The protocol this session negotiates: 3 (classic) or 4 (FD50).
    private let expectedProtocol: UInt8
    private let handshake: TuyaBLEHandshake
    private var responseWaiters: [UInt32: TuyaBLEOneShot<TuyaBLEMessage>] = [:]
    private var reportWaiters: [Int: ReportWaiter] = [:]
    private var scanWaiter: TuyaBLEOneShot<[TuyaBLEWifiNetwork]>?
    private var nextWaiterID = 0
    private var known: [UInt8: TuyaBLEDataPoint] = [:]
    private var writeTail: Task<Void, Error>?
    private var receiveTask: Task<Void, Never>?
    private var closed = false
    public private(set) var deviceInfo: TuyaBLEDeviceInfo?

    /// Collects the DPs a `set` is waiting to see echoed by the device.
    private final class ReportWaiter {
        var remaining: [UInt8: TuyaBLEDPValue]
        var heard: [UInt8: TuyaBLEDataPoint] = [:]
        let outcome = TuyaBLEOneShot<[TuyaBLEDataPoint]>()
        init(remaining: [UInt8: TuyaBLEDPValue]) { self.remaining = remaining }
    }

    private init(credentials: TuyaBLECredentials, link: TuyaBLELink, config: TuyaBLEConfig, protocolVersion: UInt8,
                 security: TuyaBLESecurity, handshake: TuyaBLEHandshake) {
        self.credentials = credentials
        self.tag = TuyaBLELog.tag(credentials.uuid)
        self.link = link
        self.config = config
        self.keys = TuyaBLEKeys(credentials: credentials, security: security)
        self.expectedProtocol = protocolVersion
        self.handshake = handshake
        // Protocol 4 opens with the device-info marker; the reply's version takes over afterwards.
        self.headerVersion = protocolVersion == TuyaBLEWire.protocolVersion4 ? handshake.deviceInfoHeaderVersion : protocolVersion
    }

    // MARK: - Connecting

    /// Finds the device (unless `peripheralID` is given), connects, logs in and pairs.
    /// `protocolVersion` (3 or 4) applies when `peripheralID` is given; a found device brings its
    /// own from its advert. Protocol 4 uses Security V2 when the credentials carry a valid
    /// `secKey` (and the advert, when there is one, does not say the firmware lacks it), the
    /// classic keys otherwise; protocol 3 never uses `secKey`. `handshake` only affects protocol 4.
    public static func connect(credentials: TuyaBLECredentials, transport: TuyaBLETransport,
                               config: TuyaBLEConfig, peripheralID: String? = nil,
                               protocolVersion: UInt8 = TuyaBLEWire.supportedProtocolVersion,
                               handshake: TuyaBLEHandshake = TuyaBLEHandshake()) async throws -> TuyaBLESession {
        guard credentials.isUsable else { throw TuyaBLEError.invalidCredentials }
        try config.validate()
        try handshake.validate()
        var target = peripheralID
        var version = protocolVersion
        var advertisedV2: Bool?
        if target == nil {
            let found = try await find(credentials: credentials, transport: transport, timeout: config.findTimeout)
            target = found.id
            version = found.version
            advertisedV2 = found.securityV2Supported
        }
        guard let target else { throw TuyaBLEError.deviceNotFound }
        guard version == TuyaBLEWire.supportedProtocolVersion || version == TuyaBLEWire.protocolVersion4 else {
            throw TuyaBLEError.unsupportedProtocol(version)
        }
        let useV2 = version == TuyaBLEWire.protocolVersion4 && credentials.secKeyBytes != nil && advertisedV2 != false
        let security: TuyaBLESecurity = useV2 ? .v2 : .classic
        TuyaBLELog.ble.notice("\(TuyaBLELog.tag(credentials.uuid), privacy: .public) connecting: protocol \(version), login flag \(security.loginFlag)")
        let link = try await transport.connect(target, timeout: config.connectTimeout, protocolVersion: version)
        let session = TuyaBLESession(credentials: credentials, link: link, config: config, protocolVersion: version,
                                     security: security, handshake: handshake)
        await session.startReceiving()
        do {
            try await session.login()
        } catch {
            await session.disconnect()
            throw error
        }
        return session
    }

    /// Listens for the advert whose decrypted uuid is the credentials' uuid.
    static func find(credentials: TuyaBLECredentials, transport: TuyaBLETransport,
                     timeout: TimeInterval) async throws -> (id: String, version: UInt8, securityV2Supported: Bool?) {
        let nanoseconds = try TuyaBLETimeout.nanoseconds(timeout)
        return try await withThrowingTaskGroup(of: (String, UInt8, Bool?)?.self) { group in
            group.addTask {
                for await report in transport.adverts() {
                    switch TuyaBLEAdvertDecoder.decode(report.advertisement) {
                    case .supported(let info) where info.deviceUUID == credentials.uuid:
                        return (report.peripheralID, info.protocolVersion, nil)
                    case .protocol4(let info) where info.deviceUUID == credentials.uuid:
                        return (report.peripheralID, TuyaBLEWire.protocolVersion4, info.securityV2Supported)
                    default: continue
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
            guard let hit = first else { throw TuyaBLEError.deviceNotFound }
            return (id: hit.0, version: hit.1, securityV2Supported: hit.2)
        }
    }

    private func startReceiving() {
        let notifications = link.notifications
        receiveTask = Task { [weak self] in
            for await fragment in notifications {
                guard let self else { return }
                await self.receive(fragment)
            }
            await self?.linkClosed()
        }
    }

    private func login() async throws {
        let isV4 = expectedProtocol == TuyaBLEWire.protocolVersion4
        // Protocol 4: the device-info payload is the announced capacity (2 bytes), protocol 3: empty.
        TuyaBLELog.ble.info("handshake: sending device info, login flag \(self.keys.security.loginFlag), marker \(self.headerVersion << TuyaBLEWire.headerMarkerVersionShift)")
        let reply = try await request(.deviceInfo, isV4 ? handshake.deviceInfoPayload : [])
        guard reply.code == .deviceInfo else { throw TuyaBLEError.deviceInfoInvalid }
        let info = try TuyaBLEDeviceInfo(payload: reply.payload)
        TuyaBLELog.ble.info("handshake: device info received, protocol \(info.protocolVersion), bound \(info.bound), flags \(reply.payload.count > 4 ? reply.payload[4] : 0), minor \(reply.payload.count > 3 ? reply.payload[3] : 0), byte54 \(reply.payload.count > 54 ? reply.payload[54] : 0), length \(reply.payload.count)")
        TuyaBLELog.ble.info("handshake: device info \(TuyaBLEDeviceInfo.traceTail(reply.payload), privacy: .public)")
        guard info.protocolVersion == expectedProtocol else {
            throw TuyaBLEError.unsupportedProtocol(info.protocolVersion)
        }
        // FD50 adverts do not reliably carry the bound state, so the reply decides, before any pair.
        if isV4 && !info.bound { throw TuyaBLEError.deviceNotBound }
        keys.deriveSession(credentials: credentials, srand: info.srand)
        headerVersion = info.protocolVersion
        deviceInfo = info
        TuyaBLELog.ble.info("handshake: sending pair, session flag \(self.keys.security.sessionFlag)")
        let paired = try await request(.pair, TuyaBLERequests.pairPayload(credentials, securityV2: keys.security == .v2))
        guard paired.payload.count == 1 else { throw TuyaBLEError.badFrame("pair reply") }
        TuyaBLELog.ble.info("handshake: pair reply result \(paired.payload[0])")
        // 0 = paired now, 2 = already paired (the expected answer for a bound device).
        guard paired.payload[0] == 0 || paired.payload[0] == 2 else { throw TuyaBLEError.pairRejected(paired.payload[0]) }
        TuyaBLELog.ble.notice("\(self.tag, privacy: .public) handshake: logged in and paired")
    }

    // MARK: - Public API

    /// Everything the device has reported on this session so far, by DP id.
    public var dataPoints: [TuyaBLEDataPoint] { known.values.sorted { $0.id < $1.id } }

    /// Requests DEVICE_STATUS. The reply only carries a result byte; the DPs follow as
    /// separate device reports, so this listens for `window` seconds and returns what
    /// the session knows afterwards.
    public func status(window: TimeInterval) async throws -> [TuyaBLEDataPoint] {
        let windowNanoseconds = try TuyaBLETimeout.nanoseconds(window)
        do {
            let reply = try await request(.deviceStatus, [])
            guard reply.payload.count == 1 else { throw TuyaBLEError.badFrame("status reply") }
            guard reply.payload[0] == 0 else { throw TuyaBLEError.statusRejected(reply.payload[0]) }
        } catch TuyaBLEError.timeout(let stage) where stage.hasPrefix("reply") {
            // Some firmware (protocol 4, and protocol 3 fans seen 2026-12-16) reports its DPs, or
            // nothing, without acknowledging the query: listen anyway instead of dropping the link.
            TuyaBLELog.ble.notice("\(self.tag, privacy: .public) status: no reply to the query, listening for reports anyway")
        }
        try await Task.sleep(nanoseconds: windowNanoseconds)
        try ensureOpen()
        TuyaBLELog.ble.notice("\(self.tag, privacy: .public) status: \(self.known.count, privacy: .public) data points known")
        return dataPoints
    }

    /// Sends SEND_DPS and returns once the device's own report echoes every DP (within
    /// `confirmTimeout`). The waiter is registered before the write: a report can beat the ack.
    ///
    /// Once every write frame has gone out, a missing confirmation (timeout) throws `notConfirmed`
    /// instead of `timeout`; a dropped link still throws `disconnected`, so the caller can tell "sent, not
    /// confirmed" from "never reached". `hooks` lets a caller gate the write (claim) and learn that it
    /// went out (written); a refused claim throws before anything is sent.
    public func set(_ dataPoints: [TuyaBLEDataPoint], hooks: TuyaBLEWriteHooks? = nil) async throws -> [TuyaBLEDataPoint] {
        try ensureOpen()
        guard !dataPoints.isEmpty else { return [] }
        if expectedProtocol == TuyaBLEWire.protocolVersion4 { return try await setV4(dataPoints, hooks: hooks) }
        let payload = try TuyaBLEDPCodec.encode(dataPoints)
        let waiter = ReportWaiter(remaining: Dictionary(dataPoints.map { ($0.id, $0.value) }) { _, last in last })
        let waiterID = nextWaiterID
        nextWaiterID += 1
        reportWaiters[waiterID] = waiter
        defer { reportWaiters[waiterID] = nil }
        if let hooks, !hooks.claim() { throw TuyaBLEError.timeout("bluetooth attempt") }
        _ = try await transmit(.sendDPs, payload, responseTo: 0)
        hooks?.written()
        do {
            return try await waiter.outcome.value(timeout: config.confirmTimeout, stage: "device report")
        } catch let error as TuyaBLEError where Self.isMissingConfirmation(error) {
            throw TuyaBLEError.notConfirmed
        }
    }

    /// A failure that, after the write went out, only means "no confirmation came back in time".
    /// A dropped link stays `disconnected`: the caller learns the link is gone.
    private static func isMissingConfirmation(_ error: TuyaBLEError) -> Bool {
        if case .timeout = error { return true }
        return false
    }

    /// Protocol 4 write (0x0027). The device's acknowledgement is the confirmation: its response must
    /// answer this request, echo the 5-byte header (version 0 + sequence) and carry result 0. A report
    /// echo is not awaited; the returned DPs are the ones written.
    private func setV4(_ dataPoints: [TuyaBLEDataPoint], hooks: TuyaBLEWriteHooks?) async throws -> [TuyaBLEDataPoint] {
        // Like the reference, the datapoint sequence comes from the same counter as the packet sequence.
        let dpSeq = nextSeq
        nextSeq &+= 1
        let payload = try TuyaBLEV4Codec.encodeWrite(seq: dpSeq, dataPoints)
        let header = Array(payload[0..<TuyaBLEV4Codec.writeHeaderSize])
        if let hooks, !hooks.claim() { throw TuyaBLEError.timeout("bluetooth attempt") }
        let waiter = TuyaBLEOneShot<TuyaBLEMessage>()
        let seq = try await transmit(.sendDPsV4, payload, responseTo: 0, registering: waiter)
        defer { responseWaiters[seq] = nil }
        hooks?.written()
        let reply: TuyaBLEMessage
        do {
            reply = try await waiter.value(timeout: config.responseTimeout, stage: "reply to code \(TuyaBLECode.sendDPsV4.rawValue)")
        } catch let error as TuyaBLEError where Self.isMissingConfirmation(error) {
            throw TuyaBLEError.notConfirmed
        }
        guard reply.code == .sendDPsV4 else { throw TuyaBLEError.badFrame("v4 write reply") }
        try TuyaBLEV4Codec.checkWriteResponse(reply.payload, header: header)
        return dataPoints
    }

    /// Sends the Wi-Fi network to a bound device (docs/tuya-ble-activation.md section 11). A device
    /// with the security flag takes the PSK variant (code 0x801B; `securityConfig` is asked for the
    /// cloud's config first); any other takes code 28. Returns the device's status byte (0 = done),
    /// or nil when the data went out but the device gave no usable status (no answer within the
    /// response timeout, or an answer of another shape): that is not a failure, the join may still
    /// happen (the caller checks the cloud). The link is kept open then. Nothing about the network
    /// is logged.
    public func sendWifi(_ wifi: TuyaBLEWifiRequest, securityConfig: TuyaBLEWifiRegProvider) async throws -> UInt8? {
        try ensureOpen()
        guard let capabilities = deviceInfo?.wifi else { throw TuyaBLEError.deviceInfoInvalid }
        let code: TuyaBLECode
        let payload: [UInt8]
        if capabilities.securityFlag {
            guard let level = capabilities.securityLevel else { throw TuyaBLEError.invalidValue("securityLevel") }
            let reg = try await securityConfig(level)
            let json = try TuyaBLEWifiPayload.json(wifi, reg: reg)
            payload = try TuyaBLEWifiPayload.pskPayload(json: json, packetMaxSize: capabilities.packetMaxSize)
            code = .sendAppData
        } else {
            payload = TuyaBLEWifiPayload.legacyPayload(json: try TuyaBLEWifiPayload.json(wifi, reg: nil))
            code = .sendWifiInfo
        }
        // Progress from an earlier attempt on this link must not be read as this one's.
        wifiProgress = []
        wifiJoinResults = []
        // The size is left out on purpose: it would give away the length of the name and password.
        // Whether a password was given at all is no secret and tells an empty send apart.
        TuyaBLELog.ble.notice("\(self.tag, privacy: .public) wifi: sending over \(capabilities.securityFlag ? "psk" : "legacy", privacy: .public) channel, password given \(!wifi.password.isEmpty, privacy: .public)")
        let reply: TuyaBLEMessage
        do {
            reply = try await request(code, payload)
        } catch TuyaBLEError.timeout(let stage) where stage.hasPrefix("reply") {
            TuyaBLELog.ble.notice("\(self.tag, privacy: .public) wifi: no reply from the device")
            return nil
        }
        // PSK reply: 2 flag bytes + status. Legacy reply: the status byte alone. Once the data is
        // out, an odd reply is "no usable status", not a failure: the join may still happen.
        let statusAt = code == .sendAppData ? TuyaBLEWifiPayload.unfragmentedFlags.count : 0
        guard reply.code == code, reply.payload.count > statusAt else {
            TuyaBLELog.ble.info("wifi: unexpected reply, code \(reply.rawCode, privacy: .public), \(reply.payload.count, privacy: .public) bytes")
            return nil
        }
        let status = reply.payload[statusAt]
        TuyaBLELog.ble.notice("\(self.tag, privacy: .public) wifi: device status \(status, privacy: .public)")
        return status
    }

    /// Asks the device to scan for nearby Wi-Fi networks (code 0x801E) and waits up to
    /// `timeoutSeconds` for its list (a 0x801F notification, subcode 3). Throws `wifiScanUnsupported`
    /// when DEVICE_INFO did not announce the scan, `timeout` when no list arrived, `badFrame` when
    /// one arrived that does not parse, `disconnected` when the link drops meanwhile. One scan at a
    /// time. Network names are returned, never logged.
    public func scanWifi(count: Int, timeoutSeconds: Double) async throws -> [TuyaBLEWifiNetwork] {
        try ensureOpen()
        guard let capabilities = deviceInfo?.wifi else { throw TuyaBLEError.deviceInfoInvalid }
        guard capabilities.scanSupported else { throw TuyaBLEError.wifiScanUnsupported }
        guard scanWaiter == nil else { throw TuyaBLEError.busy }
        let payload = try TuyaBLEWifiScan.requestPayload(count: count)
        // Registered before the write: the list can follow the write at once.
        let waiter = TuyaBLEOneShot<[TuyaBLEWifiNetwork]>()
        scanWaiter = waiter
        defer { scanWaiter = nil }
        return try await withTaskCancellationHandler {
            TuyaBLELog.ble.notice("\(self.tag, privacy: .public) wifi scan: requested")
            // Any answer to the request itself is ignored: the result is the notification.
            try await transmit(.fetchWifiList, payload, responseTo: 0)
            return try await waiter.value(timeout: timeoutSeconds, stage: "wifi scan")
        } onCancel: {
            waiter.fulfil(.failure(CancellationError()))
        }
    }

    /// The device's progress notifications since login, oldest first (three integers each).
    public private(set) var wifiProgress: [TuyaBLEWifiProgress] = []

    /// Protocol 3 join results (command 34) since the last send, oldest first: one type byte each.
    public private(set) var wifiJoinResults: [UInt8] = []

    /// False once the session was disconnected or its link dropped.
    public var isOpen: Bool { !closed }

    public func disconnect() async {
        closed = true
        receiveTask?.cancel()
        failWaiters(TuyaBLEError.disconnected)
        await link.disconnect()
    }

    // MARK: - Sending

    private func ensureOpen() throws {
        if closed { throw TuyaBLEError.disconnected }
    }

    /// Sends one message and returns its sequence number.
    @discardableResult
    private func transmit(_ code: TuyaBLECode, _ payload: [UInt8], responseTo: UInt32,
                          registering waiter: TuyaBLEOneShot<TuyaBLEMessage>? = nil) async throws -> UInt32 {
        try ensureOpen()
        let seq = nextSeq
        nextSeq &+= 1
        if let waiter { responseWaiters[seq] = waiter }
        let message = TuyaBLEMessage(seq: seq, responseTo: responseTo, code: code, payload: payload)
        let body = try TuyaBLEMessageCodec.seal(message, keys: keys, iv: config.ivSource())
        let fragments = TuyaBLEWire.fragment(body, protocolVersion: headerVersion)
        // One message at a time on the radio: fragments of two messages must never interleave.
        let previous = writeTail
        let link = self.link
        let task = Task<Void, Error> {
            _ = await previous?.result
            for fragment in fragments { try await link.write(fragment) }
        }
        writeTail = task
        // A write the radio never completes must not hang the caller (or every write queued
        // behind it): bound it with the response timeout, and on expiry drop the link, which
        // also releases the stuck write.
        let written = TuyaBLEOneShot<Void>()
        Task { written.fulfil(await task.result) }
        do { try await written.value(timeout: config.responseTimeout, stage: "write") } catch {
            responseWaiters[seq] = nil
            if case TuyaBLEError.timeout = error { await disconnect() }
            throw error
        }
        TuyaBLELog.ble.debug("sent #\(seq) code \(code.rawValue) in \(fragments.count) fragments")
        return seq
    }

    private func request(_ code: TuyaBLECode, _ payload: [UInt8]) async throws -> TuyaBLEMessage {
        let waiter = TuyaBLEOneShot<TuyaBLEMessage>()
        let seq = try await transmit(code, payload, responseTo: 0, registering: waiter)
        defer { responseWaiters[seq] = nil }
        return try await waiter.value(timeout: config.responseTimeout, stage: "reply to code \(code.rawValue)")
    }

    // MARK: - Receiving

    private func receive(_ fragment: [UInt8]) {
        do {
            guard let frame = try reassembler.feed(fragment) else { return }
            // The security flag is not secret; it tells which key scheme a device answered with.
            TuyaBLELog.ble.info("frame received: security flag \(frame.body.first ?? 0), header version \(frame.protocolVersion)")
            let message = try TuyaBLEMessageCodec.open(frame.body, keys: keys)
            dispatch(message)
        } catch {
            TuyaBLELog.ble.error("dropped notification: \(String(describing: error))")
            // A reply that cannot be opened (wrong key, bad CRC) will never match; fail fast.
            for waiter in responseWaiters.values { waiter.fulfil(.failure(error)) }
        }
    }

    private func dispatch(_ message: TuyaBLEMessage) {
        TuyaBLELog.ble.debug("received #\(message.seq) code \(message.rawCode) responseTo \(message.responseTo)")
        switch message.code {
        case .receiveDP: report(message, flagsAt: nil, timeAt: nil)
        case .receiveTimeDP: report(message, flagsAt: nil, timeAt: 0)
        case .receiveSignDP: report(message, flagsAt: 2, timeAt: nil)
        case .receiveSignTimeDP: report(message, flagsAt: 2, timeAt: 3)
        case .receiveDPV4: reportV4(message, timed: false)
        case .receiveTimeDPV4: reportV4(message, timed: true)
        case .receiveTime1Request, .receiveTime2Request: answerTimeRequest(message)
        case .activateStatus: noteActivateStatus(message.payload)
        case .wifiJoinResult where message.responseTo == 0: noteJoinResult(message)
        case .netStatus where message.responseTo == 0:
            TuyaBLELog.ble.notice("\(self.tag, privacy: .public) wifi: device net status \(message.payload.first ?? 0, privacy: .public), \(message.payload.count, privacy: .public) bytes")
        default:
            // Anything else the device starts on its own is logged by code and size only, so a
            // message this app does not know yet still shows up in a log collect.
            if message.responseTo == 0, message.code == nil {
                TuyaBLELog.ble.notice("\(self.tag, privacy: .public) device message with unknown code \(message.rawCode, privacy: .public), \(message.payload.count, privacy: .public) bytes")
            }
        }
        if message.responseTo != 0, let waiter = responseWaiters.removeValue(forKey: message.responseTo) {
            waiter.fulfil(.success(message))
        }
    }

    /// Keeps and logs a 0x801F notification, and never acks it. A Wi-Fi list (subcode 3) goes to the
    /// waiting scan; progress (subcode 4) is kept as three integers; anything else is logged as its
    /// subcode, size and JSON key names. No values are logged: they may be network names.
    private func noteActivateStatus(_ payload: [UInt8]) {
        let subcode = TuyaBLEWifiScan.subcode(payload)
        if subcode == TuyaBLEWifiScan.listSubcode {
            noteWifiList(Array(payload.dropFirst(TuyaBLEWifiScan.notificationHeaderSize)))
            return
        }
        guard let progress = TuyaBLEWifiProgress.parse(payload) else {
            let keys = TuyaBLEWifiScan.topLevelKeys(Array(payload.dropFirst(TuyaBLEWifiScan.notificationHeaderSize)))
            TuyaBLELog.ble.info("wifi: notification subcode \(subcode ?? 0, privacy: .public), \(payload.count) bytes, keys \(keys?.joined(separator: ",") ?? "none", privacy: .public)")
            return
        }
        wifiProgress.append(progress)
        let header = progress.header.map { String(format: "%02x", $0) }.joined()
        // Notice level, so the iPhone keeps it for a later log collect (info lines are not stored).
        TuyaBLELog.ble.notice("\(self.tag, privacy: .public) wifi progress: header \(header, privacy: .public) type \(progress.type, privacy: .public) stage \(progress.stage, privacy: .public) status \(progress.status, privacy: .public)")
    }

    /// A protocol 3 join result (command 34): keeps its type byte, logs it, and acks it with `00` on
    /// the same code, as the SDK does. An empty payload is logged and still acked.
    private func noteJoinResult(_ message: TuyaBLEMessage) {
        if let type = message.payload.first { wifiJoinResults.append(type) }
        TuyaBLELog.ble.notice("\(self.tag, privacy: .public) wifi join result: type \(message.payload.first.map(String.init) ?? "none", privacy: .public), \(message.payload.count, privacy: .public) bytes")
        sendAck(message, [0x00])
    }

    /// A subcode-3 notification: hands the parsed list to the waiting scan. Without a waiting scan
    /// (a late or unasked list) it is dropped.
    private func noteWifiList(_ json: [UInt8]) {
        guard let networks = TuyaBLEWifiScan.parseList(json) else {
            TuyaBLELog.ble.info("wifi scan: list did not parse, \(json.count, privacy: .public) bytes")
            scanWaiter?.fulfil(.failure(TuyaBLEError.badFrame("wifi list")))
            return
        }
        let strongest = networks.compactMap(\.rssi).max()
        TuyaBLELog.ble.notice("\(self.tag, privacy: .public) wifi scan: \(networks.count, privacy: .public) networks, strongest rssi \(strongest.map(String.init) ?? "none", privacy: .public)")
        let others = TuyaBLEWifiScan.otherEntryKeys(json)
        if !others.isEmpty {
            TuyaBLELog.ble.info("wifi scan: other entry keys \(others.joined(separator: ","), privacy: .public)")
        }
        scanWaiter?.fulfil(.success(networks))
    }

    /// Parses a DP report, updates the known state, wakes `set` waiters and acks the device.
    /// Layouts: 0x8001 [dps]; 0x8003 [time][dps]; 0x8004 [seq:2][flags:1][dps];
    /// 0x8005 [seq:2][flags:1][time][dps]. ha_tuya_ble starts the 0x8004 DPs at byte 2
    /// (its flags byte); this reads them after the flags byte, like 0x8005.
    private func report(_ message: TuyaBLEMessage, flagsAt: Int?, timeAt: Int?) {
        let bytes = message.payload
        do {
            var start = 0
            if let timeAt { start = try TuyaBLEReportTime.end(of: bytes, at: timeAt) }
            else if flagsAt != nil { start = 3 }
            guard bytes.count >= start else { throw TuyaBLEError.badFrame("report header") }
            let dataPoints = try TuyaBLEDPCodec.decode(bytes, from: start)
            applyReport(dataPoints)
            var ack: [UInt8] = []
            if flagsAt != nil { ack = Array(bytes[0..<3].prefix(2)) + [bytes[2], 0] }
            sendAck(message, ack)
        } catch {
            TuyaBLELog.ble.error("bad report: \(String(describing: error))")
        }
    }

    /// Protocol 4 report (0x8006, or 0x8007 with a time block). A report that does not parse
    /// changes nothing and is not acknowledged; bit 7 of the type byte means no acknowledgement.
    private func reportV4(_ message: TuyaBLEMessage, timed: Bool) {
        do {
            let parsed = try TuyaBLEV4Codec.parseReport(message.payload, timed: timed)
            TuyaBLELog.ble.debug("v4 report #\(message.seq): \(parsed.dataPoints.count) data points")
            applyReport(parsed.dataPoints)
            if parsed.needsAck { sendAck(message, parsed.ack) }
        } catch {
            TuyaBLELog.ble.error("bad v4 report: \(String(describing: error))")
        }
    }

    /// Stores reported DPs and wakes `set` waiters whose DPs are now echoed.
    private func applyReport(_ dataPoints: [TuyaBLEDataPoint]) {
        for dp in dataPoints { known[dp.id] = dp }
        for waiter in reportWaiters.values {
            for dp in dataPoints {
                waiter.heard[dp.id] = dp
                if let wanted = waiter.remaining[dp.id], Self.confirms(wanted, dp.value) { waiter.remaining[dp.id] = nil }
            }
            if waiter.remaining.isEmpty {
                waiter.outcome.fulfil(.success(waiter.heard.values.sorted { $0.id < $1.id }))
            }
        }
    }

    /// Value and enum share a number space on the wire; compare by number when both are integers.
    static func confirms(_ wanted: TuyaBLEDPValue, _ reported: TuyaBLEDPValue) -> Bool {
        if wanted == reported { return true }
        switch (wanted, reported) {
        case (.value(let a), .enum(let b)), (.enum(let a), .value(let b)): return a == b
        default: return false
        }
    }

    private func sendAck(_ message: TuyaBLEMessage, _ payload: [UInt8]) {
        guard let code = message.code else { return }
        Task { [self] in
            do { try await transmit(code, payload, responseTo: message.seq) } catch {
                TuyaBLELog.ble.error("ack failed: \(String(describing: error))")
            }
        }
    }

    /// 0x8011: ASCII milliseconds + zone; 0x8012: y m d h mi s weekday(Mon=0) + zone.
    /// The zone is hundredths of an hour east of UTC, as ha_tuya_ble sends it.
    private func answerTimeRequest(_ message: TuyaBLEMessage) {
        guard message.payload.isEmpty, let code = message.code else { return }
        let now = config.now()
        let zone = config.timeZone()
        let zoneBytes = TuyaBLEMessageCodec.be16(UInt16(bitPattern: Int16(clamping: zone.secondsFromGMT(for: now) / TuyaBLEReportTime.zoneDivisor)))
        var payload: [UInt8]
        if code == .receiveTime1Request {
            payload = Array(String(Int(now.timeIntervalSince1970 * 1000)).utf8) + zoneBytes
        } else {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: now)
            let fields = [(parts.year ?? 0) % 100, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
                          parts.minute ?? 0, parts.second ?? 0, ((parts.weekday ?? 1) + 5) % 7]
            payload = fields.map { UInt8(clamping: $0) } + zoneBytes
        }
        sendAck(message, payload)
    }

    private func linkClosed() {
        closed = true
        failWaiters(TuyaBLEError.disconnected)
    }

    private func failWaiters(_ error: Error) {
        for waiter in responseWaiters.values { waiter.fulfil(.failure(error)) }
        for waiter in reportWaiters.values { waiter.outcome.fulfil(.failure(error)) }
        scanWaiter?.fulfil(.failure(error))
        responseWaiters.removeAll()
    }
}

/// Timestamp parsing for the "time" report variants (ha_tuya_ble _parse_timestamp).
enum TuyaBLEReportTime {
    /// Seconds-east-of-UTC divisor that yields hundredths of an hour.
    static let zoneDivisor = 36
    static let millisecondDigits = 13
    static let secondsWidth = 4

    /// Index just past the timestamp starting at `position`: type 0 = 13 ASCII digits (ms),
    /// type 1 = 4-byte seconds.
    static func end(of bytes: [UInt8], at position: Int) throws -> Int {
        guard position < bytes.count else { throw TuyaBLEError.badFrame("timestamp") }
        let width: Int
        switch bytes[position] {
        case 0: width = millisecondDigits
        case 1: width = secondsWidth
        default: throw TuyaBLEError.badFrame("timestamp type")
        }
        guard position + 1 + width <= bytes.count else { throw TuyaBLEError.badFrame("timestamp length") }
        return position + 1 + width
    }
}
