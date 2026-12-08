import Darwin
import Foundation

/// Refreshes the ARP table by touching every host of a subnet (lan_recovery.sweep).
public protocol SubnetSweeping: Sendable {
    /// Sweeps the subnet that routes to `ip`; returns how many hosts were probed.
    func sweep(near ip: String) async -> Int
}

/// An IPv4 network as base address and prefix length.
public struct IPv4Network: Equatable, Sendable {
    public var base: UInt32
    public var prefix: Int

    public init(base: UInt32, prefix: Int) {
        let mask = prefix == 0 ? 0 : UInt32.max << UInt32(32 - prefix)
        self.base = base & mask
        self.prefix = prefix
    }

    /// Python ipaddress `num_addresses`.
    public var addressCount: Int { 1 << (32 - prefix) }

    /// Usable hosts: everything but the network and broadcast address.
    public var hosts: [UInt32] {
        guard addressCount > 2 else { return addressCount == 2 ? [base, base + 1] : [base] }
        return (1..<(addressCount - 1)).map { base + UInt32($0) }
    }

    public static func text(_ address: UInt32) -> String {
        "\(address >> 24 & 0xff).\(address >> 16 & 0xff).\(address >> 8 & 0xff).\(address & 0xff)"
    }

    public static func address(_ text: String) -> UInt32? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard parts.count == 4, text.split(separator: ".").count == 4 else { return nil }
        return parts.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    /// The network of the interface that holds `address`, read from `ifconfig`
    /// text in any of the three styles lan_recovery.parse_network accepts
    /// (macOS hex mask, dotted mask, CIDR).
    public static func parse(ifconfig text: String, holding address: String) -> IPv4Network? {
        guard let own = Self.address(address) else { return nil }
        for line in text.components(separatedBy: .newlines) {
            for style in styles {
                let range = NSRange(line.startIndex..., in: line)
                guard let match = style.expression.firstMatch(in: line, range: range),
                      let hostRange = Range(match.range(at: 1), in: line), String(line[hostRange]) == address,
                      let maskRange = Range(match.range(at: 2), in: line),
                      let prefix = style.prefix(String(line[maskRange])) else { continue }
                return IPv4Network(base: own, prefix: prefix)
            }
        }
        return nil
    }

    private struct Style {
        let expression: NSRegularExpression
        let prefix: (String) -> Int?
    }

    private static func prefix(ofMask mask: UInt32) -> Int? {
        let ones = mask.nonzeroBitCount
        return mask == (ones == 0 ? 0 : UInt32.max << UInt32(32 - ones)) ? ones : nil
    }

    // swiftlint:disable force_try
    private static let styles: [Style] = [
        Style(expression: try! NSRegularExpression(pattern: #"inet\s+(\d{1,3}(?:\.\d{1,3}){3})\s+netmask\s+0x([0-9A-Fa-f]{8})"#),
              prefix: { UInt32($0, radix: 16).flatMap(prefix(ofMask:)) }),
        Style(expression: try! NSRegularExpression(
            pattern: #"inet\s+(?:addr:)?(\d{1,3}(?:\.\d{1,3}){3})\s+(?:netmask\s+|Mask:)(\d{1,3}(?:\.\d{1,3}){3})"#),
              prefix: { address($0).flatMap(prefix(ofMask:)) }),
        Style(expression: try! NSRegularExpression(pattern: #"inet\s+(\d{1,3}(?:\.\d{1,3}){3})/(\d{1,2})"#),
              prefix: { Int($0).flatMap { (0...32).contains($0) ? $0 : nil } })
    ]
    // swiftlint:enable force_try
}

/// The Python sweep, ported: one empty UDP datagram per host to a closed port
/// (the kernel ARPs the host; the Tuya ports never see traffic), paced, then a
/// settle wait for replies. A subnet larger than `maxHosts` is never swept.
public struct UDPSubnetSweeper: SubnetSweeping {
    /// Sends one empty datagram to a host; failures are expected and ignored.
    public typealias Send = @Sendable (_ host: String, _ port: Int) -> Void

    private let config: LANRecoveryConfig
    private let runner: CommandRunning
    private let send: Send

    public init(config: LANRecoveryConfig, runner: CommandRunning, send: @escaping Send = UDPSubnetSweeper.udpSend) {
        self.config = config
        self.runner = runner
        self.send = send
    }

    public func sweep(near ip: String) async -> Int {
        guard let own = Self.sourceAddress(toward: ip, port: config.sweepPort) else { return 0 }
        let text = await runner.run(config.ifconfigCommand, timeoutSeconds: config.commandTimeoutSeconds)
        guard let network = IPv4Network.parse(ifconfig: text, holding: own) else { return 0 }
        return await sweep(network, own: own)
    }

    /// Probes every host except `own`; returns the number probed.
    func sweep(_ network: IPv4Network, own: String?) async -> Int {
        guard network.addressCount - 2 <= config.sweepMaxHosts else { return 0 }
        var probed = 0
        for host in network.hosts.map(IPv4Network.text) where host != own {
            send(host, config.sweepPort)
            probed += 1
            try? await Task.sleep(nanoseconds: UInt64(config.sweepIntervalSeconds * 1_000_000_000))
        }
        try? await Task.sleep(nanoseconds: UInt64(config.sweepSettleSeconds * 1_000_000_000))
        return probed
    }

    // MARK: - Sockets

    /// The local address the kernel would use toward `ip` (connect on a UDP
    /// socket sends nothing).
    static func sourceAddress(toward ip: String, port: Int) -> String? {
        guard let target = IPv4Network.address(ip) else { return nil }
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var peer = sockaddr_in()
        peer.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        peer.sin_family = sa_family_t(AF_INET)
        peer.sin_port = in_port_t(UInt16(truncatingIfNeeded: port)).bigEndian
        peer.sin_addr.s_addr = target.bigEndian
        let connected = withUnsafePointer(to: &peer) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        return named == 0 ? IPv4Network.text(UInt32(bigEndian: local.sin_addr.s_addr)) : nil
    }

    public static let udpSend: Send = { host, port in
        guard let target = IPv4Network.address(host) else { return }
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var peer = sockaddr_in()
        peer.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        peer.sin_family = sa_family_t(AF_INET)
        peer.sin_port = in_port_t(UInt16(truncatingIfNeeded: port)).bigEndian
        peer.sin_addr.s_addr = target.bigEndian
        _ = withUnsafePointer(to: &peer) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(descriptor, nil, 0, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}
