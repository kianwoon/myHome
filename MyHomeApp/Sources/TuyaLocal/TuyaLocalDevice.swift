import Foundation

/// The outside world the device talks to; every one is replaceable so tests
/// run offline with fixed nonces, IVs and clock.
public struct TuyaLocalEnvironment: Sendable {
    public var connector: TuyaLocalConnector
    /// `count` fresh random bytes. Called for the 16-byte session nonce and for
    /// each 12-byte GCM IV (3.5), in frame order: nonce, START IV, FINISH IV,
    /// command IV. The default is the system CSPRNG; never feed it a constant.
    public var randomBytes: @Sendable (Int) -> [UInt8]
    /// tinytuya's `int(time.time())`, used as `t` in CONTROL bodies.
    public var epochSeconds: @Sendable () -> Int

    public init(connector: TuyaLocalConnector,
                randomBytes: @escaping @Sendable (Int) -> [UInt8],
                epochSeconds: @escaping @Sendable () -> Int) {
        self.connector = connector
        self.randomBytes = randomBytes
        self.epochSeconds = epochSeconds
    }

    public static let live = TuyaLocalEnvironment(
        connector: TuyaLocalNetworkConnector(),
        randomBytes: { count in
            var generator = SystemRandomNumberGenerator()
            return (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
        },
        epochSeconds: { Int(Date().timeIntervalSince1970) })
}

/// One Tuya v3.4 / v3.5 device on the LAN. Each `status()` / `set(dps:)` opens
/// its own TCP connection, negotiates a session key, sends one command and
/// closes: no heartbeat, no persistence, no retry (tinytuya's retry loops
/// belong to the exchange layer above). The local key is never logged or
/// included in an error.
public actor TuyaLocalDevice {
    public let id: String
    public let host: String
    public let version: TuyaLocalVersion
    private let key: [UInt8]
    private let config: TuyaLocalConfig
    private let environment: TuyaLocalEnvironment
    /// Next frame sequence number; tinytuya starts at 1 and keeps counting.
    private var seqno: UInt32 = 1

    public init(id: String, ip: String, localKey: String, version: TuyaLocalVersion,
                config: TuyaLocalConfig, environment: TuyaLocalEnvironment = .live) {
        self.id = id
        self.host = ip
        self.version = version
        // tinytuya: local_key.encode("latin1")
        self.key = localKey.unicodeScalars.map { $0.value <= 0xff ? UInt8($0.value) : 0x3f }
        self.config = config
        self.environment = environment
    }

    /// The device's data points: `dps` of the DP_QUERY reply.
    public func status() async throws -> [String: TuyaLocalValue] {
        let command = TuyaLocalPayloads.dpQuery()
        guard let reply = try await exchange(command) else { throw config.error(TuyaLocalErrorCode.timeout) }
        guard let dps = reply["dps"]?.objectValue else { throw config.error(TuyaLocalErrorCode.payload) }
        return dps.dictionary
    }

    /// Sends CONTROL_NEW and returns the dps the device echoed, or nil when it
    /// only acknowledged (the caller reads back).
    public func set(dps: [String: TuyaLocalValue]) async throws -> [String: TuyaLocalValue]? {
        let ordered = TuyaLocalObject(dps.keys.sorted(by: Self.dpOrder).map { ($0, dps[$0] ?? .null) })
        let command = TuyaLocalPayloads.control(dps: ordered, epochSeconds: environment.epochSeconds())
        guard let reply = try await exchange(command) else { return nil }
        return reply["dps"]?.objectValue?.dictionary
    }

    /// Data point ids in numeric order, non-numeric ids after them.
    static func dpOrder(_ lhs: String, _ rhs: String) -> Bool {
        switch (Int(lhs), Int(rhs)) {
        case let (left?, right?): return left != right ? left < right : lhs < rhs
        case (.some, nil): return true
        case (nil, .some): return false
        case (nil, nil): return lhs < rhs
        }
    }

    // MARK: - Exchange

    /// Connect, negotiate, send, read the reply. Returns nil when the device
    /// acknowledged but sent no data.
    private func exchange(_ command: TuyaLocalCommandPayload) async throws -> TuyaLocalObject? {
        // tinytuya refuses before connecting when the key is not 16 bytes.
        guard key.count == TuyaLocalCrypto.blockSize else { throw config.error(TuyaLocalErrorCode.keyOrVersion) }
        let connection: TuyaLocalConnection
        do {
            connection = try await environment.connector.connect(host: host, port: config.port, config: config)
        } catch TuyaLocalTransportError.connectTimedOut {
            throw config.error(TuyaLocalErrorCode.offline)
        } catch {
            throw config.error(TuyaLocalErrorCode.connect)
        }
        defer { connection.close() }

        let session = try await negotiate(over: connection)
        do {
            let frame = try session.encode(seqno: nextSeqno(), cmd: command.cmd, payload: command.payload,
                                           randomBytes: environment.randomBytes)
            try await connection.send(Data(frame))
        } catch {
            throw config.error(TuyaLocalErrorCode.connect)
        }
        guard let message = try await readReply(over: connection, session: session) else { return nil }
        return try decode(message, session: session)
    }

    private func nextSeqno() -> UInt32 {
        defer { seqno &+= 1 }
        return seqno
    }

    /// Reads until a frame with data arrives (tinytuya's `_send_receive`):
    /// empty acknowledgements and undecodable frames are skipped up to
    /// `emptyReplyRetries`; a timeout or close ends the wait.
    private func readReply(over connection: TuyaLocalConnection, session: TuyaLocalCodec) async throws -> TuyaLocalMessage? {
        var acknowledged = false
        var skipped = 0
        while true {
            let message: TuyaLocalMessage
            do {
                let frame = try await TuyaLocalFrameReader.readFrame(from: connection,
                                                                     maxPayloadBytes: config.maxPayloadBytes)
                message = try session.decode(frame: frame)
            } catch TuyaLocalTransportError.readTimedOut {
                if acknowledged { return nil }
                throw config.error(TuyaLocalErrorCode.timeout)
            } catch is TuyaLocalTransportError {
                if acknowledged { return nil }
                throw config.error(TuyaLocalErrorCode.payload)
            } catch {
                // A frame that failed to decode: counts like an empty reply.
                skipped += 1
                if skipped > config.emptyReplyRetries {
                    if acknowledged { return nil }
                    throw config.error(TuyaLocalErrorCode.payload)
                }
                continue
            }
            if !message.payload.isEmpty { return message }
            acknowledged = true
            skipped += 1
            if skipped > config.emptyReplyRetries { return nil }
        }
    }

    private func decode(_ message: TuyaLocalMessage, session: TuyaLocalCodec) throws -> TuyaLocalObject {
        let plaintext: [UInt8]
        do {
            plaintext = try session.plaintext(of: message)
        } catch {
            throw config.error(TuyaLocalErrorCode.payload)
        }
        do {
            return try TuyaLocalPayloads.decodeReply(plaintext, version: version)
        } catch TuyaLocalPayloads.DecodeFailure.invalidJSON(let text) {
            throw config.error(TuyaLocalErrorCode.invalidJSON, payload: text)
        } catch {
            throw config.error(TuyaLocalErrorCode.payload)
        }
    }

    // MARK: - Session key negotiation

    /// START, RESP, FINISH. Any failure (send, timeout, close, undecodable or
    /// wrong reply, bad HMAC) is 914 "Check device key or version", because
    /// that is what a wrong key or version looks like from outside.
    private func negotiate(over connection: TuyaLocalConnection) async throws -> TuyaLocalCodec {
        let failure = config.error(TuyaLocalErrorCode.keyOrVersion)
        let negotiating = TuyaLocalCodec(version: version, key: key, maxPayloadBytes: config.maxPayloadBytes)
        let localNonce = environment.randomBytes(TuyaLocalNegotiation.nonceSize)
        guard localNonce.count == TuyaLocalNegotiation.nonceSize else { throw failure }
        do {
            let start = try negotiating.encode(seqno: nextSeqno(), cmd: TuyaLocalCommand.sessionKeyStart,
                                               payload: localNonce, randomBytes: environment.randomBytes)
            try await connection.send(Data(start))
            guard let response = try await readNegotiationReply(over: connection, codec: negotiating),
                  let accepted = TuyaLocalNegotiation.accept(response: response, codec: negotiating,
                                                             localNonce: localNonce) else { throw failure }
            let finish = try negotiating.encode(seqno: nextSeqno(), cmd: TuyaLocalCommand.sessionKeyFinish,
                                                payload: accepted.finishPayload,
                                                randomBytes: environment.randomBytes)
            try await connection.send(Data(finish))
            if config.sendWaitSeconds > 0 {
                try await Task.sleep(nanoseconds: UInt64(config.sendWaitSeconds * 1_000_000_000))
            }
            let sessionKey = try TuyaLocalNegotiation.sessionKey(
                version: version, realKey: key, localNonce: localNonce, remoteNonce: accepted.remoteNonce)
            return TuyaLocalCodec(version: version, key: sessionKey, maxPayloadBytes: config.maxPayloadBytes)
        } catch {
            throw failure
        }
    }

    /// The first frame with a payload, within `negotiationReadAttempts` reads
    /// (XenonDevice._send_receive_quick). A read timeout or a close ends it.
    private func readNegotiationReply(over connection: TuyaLocalConnection,
                                      codec: TuyaLocalCodec) async throws -> TuyaLocalMessage? {
        var remaining = config.negotiationReadAttempts
        while remaining > 0 {
            do {
                let frame = try await TuyaLocalFrameReader.readFrame(from: connection,
                                                                     maxPayloadBytes: config.maxPayloadBytes)
                let message = try codec.decode(frame: frame)
                if !message.payload.isEmpty { return message }
            } catch is TuyaLocalTransportError {
                return nil
            } catch {
                // undecodable frame: spends one attempt
            }
            remaining -= 1
        }
        return nil
    }
}
