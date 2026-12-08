import Foundation

/// An async mutual-exclusion lock. Actor isolation does not serialise across
/// `await`, and the exchange must hold its device across the whole network
/// round trip, so this queues waiters explicitly. `release` is synchronous so
/// it can sit in a `defer`. FIFO; a cancelled waiter still takes its turn and
/// releases it (the body is short-lived and checks cancellation itself).
final class AsyncMutex: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        await withCheckedContinuation { enqueue($0) }
    }

    /// Grants the lock at once when free, else queues the caller.
    private func enqueue(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        if !held {
            held = true
            lock.unlock()
            continuation.resume()
            return
        }
        waiters.append(continuation)
        lock.unlock()
    }

    func release() {
        lock.lock()
        if waiters.isEmpty {
            held = false
            lock.unlock()
            return
        }
        // Ownership passes straight to the next waiter: `held` stays true.
        let next = waiters.removeFirst()
        lock.unlock()
        next.resume()
    }
}

/// An async counting semaphore with the same queueing rules as `AsyncMutex`.
final class AsyncSemaphore: @unchecked Sendable {
    private let lock = NSLock()
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(count: Int) {
        available = max(count, 1)
    }

    func acquire() async {
        await withCheckedContinuation { enqueue($0) }
    }

    private func enqueue(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        if available > 0 {
            available -= 1
            lock.unlock()
            continuation.resume()
            return
        }
        waiters.append(continuation)
        lock.unlock()
    }

    func release() {
        lock.lock()
        if waiters.isEmpty {
            available += 1
            lock.unlock()
            return
        }
        let next = waiters.removeFirst()
        lock.unlock()
        next.resume()
    }
}

/// One serial lock per device id (bridge.py device_lock) plus a global cap on
/// exchanges in flight. The device lock is taken first and the slot second, so
/// a queue of requests for one busy device does not occupy slots that other
/// devices could use; a slot holder never waits on a device lock, so the two
/// cannot deadlock.
final class ExchangeGates: @unchecked Sendable {
    private let registry = NSLock()
    private var devices: [String: AsyncMutex] = [:]
    private let slots: AsyncSemaphore

    init(maxConcurrent: Int) {
        slots = AsyncSemaphore(count: maxConcurrent)
    }

    private func mutex(for id: String) -> AsyncMutex {
        registry.lock()
        defer { registry.unlock() }
        if let existing = devices[id] { return existing }
        let created = AsyncMutex()
        devices[id] = created
        return created
    }

    func run<T>(id: String, _ body: () async -> T) async -> T {
        let device = mutex(for: id)
        await device.acquire()
        defer { device.release() }
        await slots.acquire()
        defer { slots.release() }
        return await body()
    }
}
