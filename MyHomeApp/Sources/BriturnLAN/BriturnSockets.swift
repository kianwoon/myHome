import Foundation

/// Blocking BSD-socket helpers, run off the cooperative pool by `runBlocking`.
/// Discovery needs an unconnected, broadcast-capable UDP socket that receives
/// from any source, which Network.framework's NWConnection does not offer; TCP
/// uses the same layer so a timeout means exactly what Python's `settimeout` did.
/// Everything is IPv4, as the bulbs and bridge.py are.
enum BriturnSockets {
    enum Received: Equatable {
        case data([UInt8])
        case timeout
        case closed
        case failed
    }

    static func address(_ host: String, port: UInt16) -> sockaddr_in? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        return inet_pton(AF_INET, host, &addr.sin_addr) == 1 ? addr : nil
    }

    static func milliseconds(_ seconds: TimeInterval) -> Int32 {
        Int32(min(max(seconds * 1000, 0), Double(Int32.max)))
    }

    /// Wait for `events`; true when ready, false on timeout or error.
    static func wait(_ fd: Int32, events: Int16, timeout: TimeInterval) -> Bool {
        var entry = pollfd(fd: fd, events: events, revents: 0)
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let remaining = max(deadline.timeIntervalSinceNow, 0)
            let result = poll(&entry, 1, milliseconds(remaining))
            if result > 0 { return true }
            if result == 0 || errno != EINTR { return false }
        }
    }

    /// Connected TCP socket, or nil on refusal/timeout/bad address.
    static func connect(host: String, port: UInt16, timeout: TimeInterval) -> Int32? {
        guard var addr = address(host, port: port) else { return nil }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let started = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if started != 0 {
            guard errno == EINPROGRESS, wait(fd, events: Int16(POLLOUT), timeout: timeout) else {
                close(fd)
                return nil
            }
            var failure: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &size)
            guard failure == 0 else {
                close(fd)
                return nil
            }
        }
        _ = fcntl(fd, F_SETFL, flags)
        return fd
    }

    static func sendAll(_ fd: Int32, _ bytes: [UInt8], timeout: TimeInterval) -> Bool {
        var sent = 0
        while sent < bytes.count {
            guard wait(fd, events: Int16(POLLOUT), timeout: timeout) else { return false }
            let count = bytes[sent...].withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return false
            }
            sent += count
        }
        return true
    }

    static func receive(_ fd: Int32, max: Int, timeout: TimeInterval) -> Received {
        guard wait(fd, events: Int16(POLLIN), timeout: timeout) else { return .timeout }
        var buffer = [UInt8](repeating: 0, count: Swift.max(max, 1))
        let count = recv(fd, &buffer, buffer.count, 0)
        if count < 0 { return .failed }
        return count == 0 ? .closed : .data(Array(buffer[0..<count]))
    }

    /// Broadcast `probe` to every address, re-probing, and hand each datagram to `goOnAfter`;
    /// ends with the window, or once that says false.
    static func discover(config: BriturnLANConfig, goOnAfter: ([UInt8]) -> Bool) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
        let probe = Array(config.discoveryProbe.utf8)
        let targets = config.broadcastAddresses.compactMap { address($0, port: config.discoveryPort) }
        func sendProbe() {
            for var target in targets {
                _ = withUnsafePointer(to: &target) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, probe, probe.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
        sendProbe()
        let deadline = Date().addingTimeInterval(config.discoveryWindow)
        var nextProbe = Date().addingTimeInterval(config.discoveryReprobeInterval)
        var buffer = [UInt8](repeating: 0, count: max(config.discoveryReceiveBytes, 1))
        while Date() < deadline {
            if Date() >= nextProbe {
                sendProbe()
                nextProbe = Date().addingTimeInterval(config.discoveryReprobeInterval)
            }
            let slice = min(config.discoveryPollInterval, max(deadline.timeIntervalSinceNow, 0))
            guard wait(fd, events: Int16(POLLIN), timeout: slice) else { continue }
            let count = recvfrom(fd, &buffer, buffer.count, 0, nil, nil)
            if count < 0 { break }
            guard goOnAfter(Array(buffer[0..<count])) else { break }
        }
    }
}

/// Run blocking socket work on a dispatch thread instead of the cooperative pool.
func runBlocking<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
    }
}

func pause(_ seconds: TimeInterval) async {
    guard seconds > 0 else { return }
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}
