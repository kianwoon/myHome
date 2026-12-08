import Darwin
import Foundation

/// BSD-socket listener for the Tuya broadcast ports (tinytuya scanner: one
/// SO_REUSEPORT | SO_BROADCAST socket per port, bound to all interfaces).
/// A port that cannot be bound is skipped, so a busy 6666 does not hide 7000.
/// Blocks a background queue thread for the window, never the caller's.
public struct TuyaPOSIXUDPListener: TuyaUDPListening {
    public init() {}

    public func collect(ports: [Int], windowSeconds: Double, maxDatagramBytes: Int) async -> [TuyaUDPDatagram] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.listen(ports: ports, windowSeconds: windowSeconds,
                                                           maxDatagramBytes: maxDatagramBytes))
            }
        }
    }

    private static func listen(ports: [Int], windowSeconds: Double, maxDatagramBytes: Int) -> [TuyaUDPDatagram] {
        let sockets = ports.compactMap(bind)
        defer { sockets.forEach { Darwin.close($0) } }
        guard !sockets.isEmpty else { return [] }
        var polled = sockets.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
        var buffer = [UInt8](repeating: 0, count: max(maxDatagramBytes, 1))
        var received: [TuyaUDPDatagram] = []
        let deadline = Date().addingTimeInterval(windowSeconds)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            let ready = poll(&polled, nfds_t(polled.count), Int32(min(remaining * 1000, Double(Int32.max)).rounded(.up)))
            if ready <= 0 { if ready < 0 && errno != EINTR { break }; continue }
            for index in polled.indices where polled[index].revents & Int16(POLLIN) != 0 {
                if let datagram = receive(from: polled[index].fd, into: &buffer) { received.append(datagram) }
            }
        }
        return received
    }

    private static func receive(from descriptor: Int32, into buffer: inout [UInt8]) -> TuyaUDPDatagram? {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let count = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(descriptor, &buffer, buffer.count, 0, $0, &length)
            }
        }
        guard count > 0 else { return nil }
        var source = address.sin_addr
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &source, &text, socklen_t(text.count)) != nil else { return nil }
        return TuyaUDPDatagram(sender: String(cString: text), data: Data(buffer[0..<count]))
    }

    private static func bind(port: Int) -> Int32? {
        guard port > 0, port <= Int(UInt16.max) else { return nil }
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { return nil }
        var enabled: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &enabled, size)
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEPORT, &enabled, size)
        setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &enabled, size)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port)).bigEndian
        address.sin_addr.s_addr = in_addr_t(INADDR_ANY).bigEndian
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            Darwin.close(descriptor)
            return nil
        }
        return descriptor
    }
}
