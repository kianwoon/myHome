import Darwin
import Foundation

/// The active half of tinytuya's discovery (scanner.py send_discovery_request).
/// v3.5 devices stay silent until a 6699 REQ_DEVINFO datagram reaches their
/// app port; devices of older versions broadcast on their own. The values here
/// come from the caller (`TuyaProbeConfig`), none is built in.
public struct TuyaProbeConfig: Sendable, Codable, Equatable {
    /// UDP port the request is sent to (tinytuya UDPPORTAPP, 7000).
    public var port: Int
    /// Seconds between two requests inside the listening window (tinytuya BROADCASTTIME).
    public var intervalSeconds: Double

    public init(port: Int, intervalSeconds: Double) {
        self.port = port
        self.intervalSeconds = intervalSeconds
    }
}

/// One local IPv4 interface that can broadcast.
public struct TuyaDiscoveryInterface: Sendable, Equatable {
    public var address: String
    public var broadcast: String

    public init(address: String, broadcast: String) {
        self.address = address
        self.broadcast = broadcast
    }
}

/// Sends one round of discovery requests (one datagram per interface).
public protocol TuyaDiscoveryProbing: Sendable {
    func sendRound(port: Int) async
}

public enum TuyaDiscoveryProbeFrame {
    /// tinytuya command_types.REQ_DEVINFO: a protocol mandate.
    static let requestCommand: UInt32 = 0x25
    static let sequence: UInt32 = 0

    /// The 6699 request tinytuya builds for one interface address: AES-GCM under
    /// the fixed UDP key, seqno 0, no return code, payload exactly as Python's
    /// default `json.dumps({"from": "app", "ip": address})` writes it.
    public static func make(address: String, iv: [UInt8]) throws -> [UInt8] {
        let payload = "{\"from\": \"app\", \"ip\": \"\(address)\"}"
        return try TuyaLocalFraming.pack6699(seqno: sequence, cmd: requestCommand, payload: Array(payload.utf8),
                                             key: TuyaDiscovery.udpKey, iv: iv)
    }
}

/// Production prober: enumerates the interfaces, binds a broadcast socket to
/// each address and sends that interface's request to its broadcast address.
/// Every collaborator is injectable so a test never touches a socket.
public struct TuyaProbeSender: TuyaDiscoveryProbing {
    public typealias Transmit = @Sendable (_ interface: TuyaDiscoveryInterface, _ frame: [UInt8], _ port: Int) -> Bool

    private let interfaces: @Sendable () -> [TuyaDiscoveryInterface]
    private let randomBytes: @Sendable (Int) -> [UInt8]
    private let transmit: Transmit

    public init(interfaces: @escaping @Sendable () -> [TuyaDiscoveryInterface] = TuyaProbeSender.localInterfaces,
                randomBytes: @escaping @Sendable (Int) -> [UInt8] = TuyaLocalEnvironment.live.randomBytes,
                transmit: @escaping Transmit = TuyaProbeSender.broadcastSend) {
        self.interfaces = interfaces
        self.randomBytes = randomBytes
        self.transmit = transmit
    }

    public func sendRound(port: Int) async {
        let items = interfaces()
        let randomBytes = self.randomBytes
        let transmit = self.transmit
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                for item in items {
                    guard let frame = try? TuyaDiscoveryProbeFrame.make(
                        address: item.address, iv: randomBytes(TuyaLocalCrypto.gcmIVSize)) else { continue }
                    _ = transmit(item, frame, port)
                }
                continuation.resume()
            }
        }
    }

    // MARK: - Sockets

    /// Up, non-loopback IPv4 interfaces with a broadcast address that differs
    /// from their own (scanner.get_ip_to_broadcast).
    public static let localInterfaces: @Sendable () -> [TuyaDiscoveryInterface] = {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var found: [TuyaDiscoveryInterface] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        let wanted = UInt32(IFF_UP | IFF_BROADCAST)
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = UInt32(entry.pointee.ifa_flags)
            guard flags & wanted == wanted, flags & UInt32(IFF_LOOPBACK) == 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  let broadcast = entry.pointee.ifa_dstaddr,
                  let own = text(of: address), let target = text(of: broadcast), own != target else { continue }
            let item = TuyaDiscoveryInterface(address: own, broadcast: target)
            if !found.contains(item) { found.append(item) }
        }
        return found
    }

    private static func text(of address: UnsafeMutablePointer<sockaddr>) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer -> String? in
            var source = pointer.pointee.sin_addr
            guard inet_ntop(AF_INET, &source, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            return String(cString: buffer)
        }
    }

    /// Binds a broadcast-enabled UDP socket to the interface address and sends
    /// one datagram to its broadcast address.
    public static let broadcastSend: Transmit = { interface, frame, port in
        guard port > 0, port <= Int(UInt16.max) else { return false }
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { return false }
        defer { Darwin.close(descriptor) }
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &enabled, socklen_t(MemoryLayout<Int32>.size))
        var local = sockaddr_in()
        local.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, interface.address, &local.sin_addr) == 1 else { return false }
        let bound = withUnsafePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { return false }
        var remote = sockaddr_in()
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = UInt16(port).bigEndian
        guard inet_pton(AF_INET, interface.broadcast, &remote.sin_addr) == 1 else { return false }
        let sent = withUnsafePointer(to: &remote) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(descriptor, frame, frame.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return sent == frame.count
    }
}
