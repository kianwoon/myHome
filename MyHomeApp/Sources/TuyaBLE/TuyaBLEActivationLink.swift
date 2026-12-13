import Foundation

// A request/reply channel for the activation flags (11 for DEVICE_INFO, 12 for everything after),
// over a TuyaBLELink. A thin sibling of TuyaBLESession's private machinery: it knows no
// credentials, answers nothing the device pushes, and only matches replies to requests.

actor TuyaBLEActivationLink {
    private let link: TuyaBLELink
    private var keys: TuyaBLEKeys
    private let ivSource: TuyaBLEIVSource
    private let responseTimeout: TimeInterval
    private var reassembler = TuyaBLEReassembler()
    private var nextSeq: UInt32 = 1
    private var headerVersion: UInt8
    private var waiters: [UInt32: TuyaBLEOneShot<TuyaBLEMessage>] = [:]
    private var writeTail: Task<Void, Error>?
    private var receiveTask: Task<Void, Never>?
    private(set) var closed = false
    /// Diagnostic sink for what the device sends: sizes, flags, codes and sequence numbers only,
    /// never payload bytes (a reply can carry srand or keys).
    private var trace: (@Sendable (String) -> Void)?

    func setTrace(_ sink: @escaping @Sendable (String) -> Void) { trace = sink }

    init(link: TuyaBLELink, keys: TuyaBLEKeys, handshake: TuyaBLEHandshake, ivSource: @escaping TuyaBLEIVSource,
         responseTimeout: TimeInterval) {
        self.link = link
        self.keys = keys
        self.ivSource = ivSource
        self.responseTimeout = responseTimeout
        self.headerVersion = handshake.deviceInfoHeaderVersion
    }

    func start() {
        let notifications = link.notifications
        receiveTask = Task { [weak self] in
            for await fragment in notifications {
                guard let self else { return }
                await self.receive(fragment)
            }
            await self?.linkClosed()
        }
    }

    /// Switches to the session key once DEVICE_INFO supplied `srand`, and adopts the reply's protocol version.
    func beginSession(srand: [UInt8], protocolVersion: UInt8) {
        keys.deriveActivationSession(srand: srand)
        headerVersion = protocolVersion
    }

    /// Lets replies under flags 14/15 open: the SDK prepares these keys before it sends code 27,
    /// because the device may answer under them once it holds the keys.
    func prepareBound(localKey: [UInt8], secKey: [UInt8], srand: [UInt8]) {
        keys.prepareBound(localKey: localKey, secKey: secKey, srand: srand)
    }

    func disconnect() async {
        closed = true
        receiveTask?.cancel()
        fail(TuyaBLEError.disconnected)
        await link.disconnect()
    }

    /// Sends one message and waits for the reply that answers it, within `timeout` seconds.
    /// `onWritten` runs once every fragment has been accepted by the radio (before the reply is awaited).
    func request(_ code: TuyaBLECode, _ payload: [UInt8], timeout: TimeInterval? = nil,
                 onWritten: (@Sendable () -> Void)? = nil) async throws -> TuyaBLEMessage {
        guard !closed else { throw TuyaBLEError.disconnected }
        let seq = nextSeq
        nextSeq &+= 1
        let waiter = TuyaBLEOneShot<TuyaBLEMessage>()
        waiters[seq] = waiter
        defer { waiters[seq] = nil }
        let message = TuyaBLEMessage(seq: seq, responseTo: 0, code: code, payload: payload)
        let body = try TuyaBLEMessageCodec.seal(message, keys: keys, iv: ivSource())
        let fragments = TuyaBLEWire.fragment(body, protocolVersion: headerVersion)
        trace?("tx code \(code.rawValue), seq \(seq), flag \(body.first.map(String.init) ?? "none"), body \(body.count) bytes, \(fragments.count) fragments of \(fragments.map(\.count)) bytes, header version \(headerVersion)")
        // One message at a time on the radio.
        let previous = writeTail
        let link = self.link
        let task = Task<Void, Error> {
            _ = await previous?.result
            for fragment in fragments { try await link.write(fragment) }
        }
        writeTail = task
        let written = TuyaBLEOneShot<Void>()
        Task { written.fulfil(await task.result) }
        do { try await written.value(timeout: responseTimeout, stage: "write") } catch {
            if case TuyaBLEError.timeout = error { await disconnect() }
            throw error
        }
        onWritten?()
        return try await waiter.value(timeout: timeout ?? responseTimeout, stage: "reply to code \(code.rawValue)")
    }

    private func receive(_ fragment: [UInt8]) {
        trace?("rx fragment \(fragment.count) bytes")
        do {
            guard let frame = try reassembler.feed(fragment) else { return }
            trace?("rx frame header version \(frame.protocolVersion), body \(frame.body.count) bytes, flag \(frame.body.first.map(String.init) ?? "none")")
            let message = try TuyaBLEMessageCodec.open(frame.body, keys: keys)
            trace?("rx message code \(message.rawCode), seq \(message.seq), responseTo \(message.responseTo), payload \(message.payload.count) bytes")
            if message.responseTo != 0, let waiter = waiters.removeValue(forKey: message.responseTo) {
                waiter.fulfil(.success(message))
            } else if keys.security.isRelease, message.code == .release,
                      let seq = waiters.keys.min(), let waiter = waiters.removeValue(forKey: seq) {
                // The SDK takes any code-20 message as the answer to its release, whatever its ack number.
                waiter.fulfil(.success(message))
            } else {
                trace?("rx message not matched to a pending request (pending: \(waiters.keys.sorted()))")
            }
        } catch {
            trace?("rx rejected: \(error)")
            // A reply that cannot be opened (wrong key, bad CRC) will never match: fail fast.
            for waiter in waiters.values { waiter.fulfil(.failure(error)) }
        }
    }

    private func linkClosed() {
        trace?("link closed (notifications ended)")
        closed = true
        fail(TuyaBLEError.disconnected)
    }

    private func fail(_ error: Error) {
        for waiter in waiters.values { waiter.fulfil(.failure(error)) }
        waiters.removeAll()
    }
}
