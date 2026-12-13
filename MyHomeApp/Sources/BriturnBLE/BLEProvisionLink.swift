// A held Bluetooth link to one light for the add-device commands: request/reply by command id over
// the FF01 write / FF02 notify pair, with multi-segment replies reassembled. The flow talks to the
// `BriturnProvisionTransport` protocol so it can run on a fake in tests.

import Foundation

public enum BriturnProvisionError: Error, Equatable {
    /// The link could not be opened; carries the reason (no secrets).
    case connect(String)
    case notConnected
    case writeFailed(String)
    /// No reply for the command within the time.
    case timeout(command: UInt8)
    case disconnected
}

public protocol BriturnProvisionTransport: Sendable {
    func connect(timeout: TimeInterval) async throws
    /// Sends one command. With `expectReply` waits for the reply carrying the same command id
    /// (header version `version`) and returns its payload; without, returns nil right after the write.
    func request(command: UInt8, payload: [UInt8], version: UInt8, expectReply: Bool,
                 timeout: TimeInterval) async throws -> [UInt8]?
    func disconnect() async
}

public final class BLEProvisionLink: BriturnProvisionTransport, @unchecked Sendable {
    private let core: BLECentralCore
    private let id: String
    private let lock = NSLock()
    private var decoder = BriturnFrameDecoder()
    /// Replies that arrived with nobody waiting (cleared when the next request for that command starts).
    private var inbox: [UInt8: [[UInt8]]] = [:]
    private var waiters: [UInt8: CheckedContinuation<[UInt8], Error>] = [:]
    private var dropped = false
    private var opened = false

    init(core: BLECentralCore, id: String) {
        self.core = core
        self.id = id
    }

    public func connect(timeout: TimeInterval) async throws {
        resetSession()
        let result: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask { [self] in
                await withCheckedContinuation { continuation in
                    core.provisionOpen(id: id, observer: { [weak self] data in self?.receive(data) },
                                       completion: { continuation.resume(returning: $0) })
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return "connect-timeout"
            }
            let first = await group.next() ?? "cancelled"
            group.cancelAll()
            return first
        }
        if let result {
            core.provisionClose(id: id)
            throw BriturnProvisionError.connect(result)
        }
        opened = true
    }

    public func request(command: UInt8, payload: [UInt8], version: UInt8, expectReply: Bool,
                        timeout: TimeInterval) async throws -> [UInt8]? {
        guard opened else { throw BriturnProvisionError.notConnected }
        if beginRequest(command) { throw BriturnProvisionError.disconnected }
        let failure: String? = await withCheckedContinuation { continuation in
            core.provisionSend(id: id, command: command, payload: payload, version: version) { continuation.resume(returning: $0) }
        }
        if let failure { throw BriturnProvisionError.writeFailed(failure) }
        guard expectReply else { return nil }
        return try await withThrowingTaskGroup(of: [UInt8].self) { group in
            group.addTask { [self] in try await reply(for: command) }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw BriturnProvisionError.timeout(command: command)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw BriturnProvisionError.timeout(command: command) }
            return first
        }
    }

    public func disconnect() async {
        failWaiters(BriturnProvisionError.disconnected, closing: true)
        core.provisionClose(id: id)
    }

    private func resetSession() {
        lock.lock()
        defer { lock.unlock() }
        decoder = BriturnFrameDecoder()
        inbox = [:]
        dropped = false
    }

    /// Clears stale replies for `command`; true when the link has already dropped.
    private func beginRequest(_ command: UInt8) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        inbox[command] = nil
        return dropped
    }

    private func failWaiters(_ error: Error, closing: Bool = false) {
        lock.lock()
        if closing { opened = false }
        let pending = waiters
        waiters = [:]
        lock.unlock()
        for waiter in pending.values { waiter.resume(throwing: error) }
    }

    private func reply(for command: UInt8) async throws -> [UInt8] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let ready = inbox[command]?.first {
                    inbox[command]?.removeFirst()
                    lock.unlock()
                    continuation.resume(returning: ready)
                } else if dropped {
                    lock.unlock()
                    continuation.resume(throwing: BriturnProvisionError.disconnected)
                } else if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters[command] = continuation
                    lock.unlock()
                }
            }
        } onCancel: {
            failWaiters(CancellationError())
        }
    }

    private func markDropped() {
        lock.lock()
        dropped = true
        lock.unlock()
    }

    /// Notify frames (and nil when the link dropped), on the BLE queue.
    private func receive(_ data: Data?) {
        guard let data else {
            markDropped()
            failWaiters(BriturnProvisionError.disconnected)
            return
        }
        lock.lock()
        guard let message = decoder.feed([UInt8](data)) else {
            lock.unlock()
            return
        }
        if let waiter = waiters.removeValue(forKey: message.command) {
            lock.unlock()
            waiter.resume(returning: message.payload)
        } else {
            inbox[message.command, default: []].append(message.payload)
            lock.unlock()
        }
    }
}
