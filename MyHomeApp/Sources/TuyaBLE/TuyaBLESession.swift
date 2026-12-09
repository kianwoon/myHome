import Foundation

// Session layer: login (DEVICE_INFO -> session key), PAIR, DEVICE_STATUS, SEND_DPS and
// DP reports, over a TuyaBLETransport. Flow follows ha_tuya_ble (MIT). Protocol 3 only.
// No CoreBluetooth here: the transport is injected.

public actor TuyaBLESession: CustomReflectable {
    /// The session holds the credentials and derived keys: `dump` shows nothing of it.
    nonisolated public var customMirror: Mirror { Mirror(self, children: [Mirror.Child](), displayStyle: .class) }

    private let credentials: TuyaBLECredentials
    private let link: TuyaBLELink
    private let config: TuyaBLEConfig
    private var keys: TuyaBLEKeys
    private var reassembler = TuyaBLEReassembler()
    private var nextSeq: UInt32 = 1
    private var headerVersion: UInt8
    private var responseWaiters: [UInt32: TuyaBLEOneShot<TuyaBLEMessage>] = [:]
    private var reportWaiters: [Int: ReportWaiter] = [:]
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

    private init(credentials: TuyaBLECredentials, link: TuyaBLELink, config: TuyaBLEConfig, protocolVersion: UInt8) {
        self.credentials = credentials
        self.link = link
        self.config = config
        self.keys = TuyaBLEKeys(credentials: credentials)
        self.headerVersion = protocolVersion
    }

    // MARK: - Connecting

    /// Finds the device (unless `peripheralID` is given), connects, logs in and pairs.
    public static func connect(credentials: TuyaBLECredentials, transport: TuyaBLETransport,
                               config: TuyaBLEConfig, peripheralID: String? = nil) async throws -> TuyaBLESession {
        guard credentials.isUsable else { throw TuyaBLEError.invalidCredentials }
        try config.validate()
        var target = peripheralID
        var version = TuyaBLEWire.supportedProtocolVersion
        if target == nil {
            let found = try await find(credentials: credentials, transport: transport, timeout: config.findTimeout)
            target = found.id
            version = found.version
        }
        guard let target else { throw TuyaBLEError.deviceNotFound }
        TuyaBLELog.ble.debug("connecting")
        let link = try await transport.connect(target, timeout: config.connectTimeout)
        let session = TuyaBLESession(credentials: credentials, link: link, config: config, protocolVersion: version)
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
                     timeout: TimeInterval) async throws -> (id: String, version: UInt8) {
        let nanoseconds = try TuyaBLETimeout.nanoseconds(timeout)
        return try await withThrowingTaskGroup(of: (String, UInt8)?.self) { group in
            group.addTask {
                for await report in transport.adverts() {
                    if case .supported(let info) = TuyaBLEAdvertDecoder.decode(report.advertisement),
                       info.deviceUUID == credentials.uuid {
                        return (report.peripheralID, info.protocolVersion)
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
            return (id: hit.0, version: hit.1)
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
        let reply = try await request(.deviceInfo, [])
        guard reply.code == .deviceInfo else { throw TuyaBLEError.deviceInfoInvalid }
        let info = try TuyaBLEDeviceInfo(payload: reply.payload)
        guard info.protocolVersion == TuyaBLEWire.supportedProtocolVersion else {
            throw TuyaBLEError.unsupportedProtocol(info.protocolVersion)
        }
        keys.deriveSession(credentials: credentials, srand: info.srand)
        headerVersion = info.protocolVersion
        deviceInfo = info
        let paired = try await request(.pair, TuyaBLERequests.pairPayload(credentials))
        guard paired.payload.count == 1 else { throw TuyaBLEError.badFrame("pair reply") }
        // 0 = paired now, 2 = already paired.
        guard paired.payload[0] == 0 || paired.payload[0] == 2 else { throw TuyaBLEError.pairRejected(paired.payload[0]) }
        TuyaBLELog.ble.debug("logged in and paired")
    }

    // MARK: - Public API

    /// Everything the device has reported on this session so far, by DP id.
    public var dataPoints: [TuyaBLEDataPoint] { known.values.sorted { $0.id < $1.id } }

    /// Requests DEVICE_STATUS. The reply only carries a result byte; the DPs follow as
    /// separate device reports, so this listens for `window` seconds and returns what
    /// the session knows afterwards.
    public func status(window: TimeInterval) async throws -> [TuyaBLEDataPoint] {
        let windowNanoseconds = try TuyaBLETimeout.nanoseconds(window)
        let reply = try await request(.deviceStatus, [])
        guard reply.payload.count == 1 else { throw TuyaBLEError.badFrame("status reply") }
        guard reply.payload[0] == 0 else { throw TuyaBLEError.statusRejected(reply.payload[0]) }
        try await Task.sleep(nanoseconds: windowNanoseconds)
        try ensureOpen()
        return dataPoints
    }

    /// Sends SEND_DPS and returns once the device's own report echoes every DP (within
    /// `confirmTimeout`). The waiter is registered before the write: a report can beat the ack.
    public func set(_ dataPoints: [TuyaBLEDataPoint]) async throws -> [TuyaBLEDataPoint] {
        try ensureOpen()
        guard !dataPoints.isEmpty else { return [] }
        let payload = try TuyaBLEDPCodec.encode(dataPoints)
        let waiter = ReportWaiter(remaining: Dictionary(dataPoints.map { ($0.id, $0.value) }) { _, last in last })
        let waiterID = nextWaiterID
        nextWaiterID += 1
        reportWaiters[waiterID] = waiter
        defer { reportWaiters[waiterID] = nil }
        _ = try await transmit(.sendDPs, payload, responseTo: 0)
        return try await waiter.outcome.value(timeout: config.confirmTimeout, stage: "device report")
    }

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
        case .receiveTime1Request, .receiveTime2Request: answerTimeRequest(message)
        default: break
        }
        if message.responseTo != 0, let waiter = responseWaiters.removeValue(forKey: message.responseTo) {
            waiter.fulfil(.success(message))
        }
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
            var ack: [UInt8] = []
            if flagsAt != nil { ack = Array(bytes[0..<3].prefix(2)) + [bytes[2], 0] }
            sendAck(message, ack)
        } catch {
            TuyaBLELog.ble.error("bad report: \(String(describing: error))")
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
