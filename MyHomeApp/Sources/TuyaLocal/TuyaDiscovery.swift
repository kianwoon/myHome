import CryptoKit
import Foundation

/// What a discovery scan listens for. The caller supplies it; the ports and the
/// window are tinytuya's UDPPORT / UDPPORTS / UDPPORTAPP and SCANTIME in the
/// repo, but nothing here defaults to them.
public struct TuyaDiscoveryConfig: Sendable, Codable, Equatable {
    /// UDP ports to listen on (tinytuya scanner: 6666, 6667, 7000).
    public var ports: [Int]
    /// Seconds to listen (tinytuya SCANTIME).
    public var windowSeconds: Double
    /// Largest datagram read (tinytuya recvfrom size).
    public var maxDatagramBytes: Int
    /// Active request for v3.5 devices (they only announce when asked); nil
    /// listens passively.
    public var probe: TuyaProbeConfig?

    public init(ports: [Int], windowSeconds: Double, maxDatagramBytes: Int, probe: TuyaProbeConfig? = nil) {
        self.ports = ports
        self.windowSeconds = windowSeconds
        self.maxDatagramBytes = maxDatagramBytes
        self.probe = probe
    }
}

/// One device heard on the LAN.
public struct TuyaDiscoveredDevice: Sendable, Equatable {
    public var id: String
    /// The datagram's source address (what tinytuya's scanner keys on).
    public var ip: String
    /// The device's own protocol claim, e.g. "3.3" or "3.5"; nil when absent.
    public var version: String?
    public var productKey: String?

    public init(id: String, ip: String, version: String?, productKey: String?) {
        self.id = id
        self.ip = ip
        self.version = version
        self.productKey = productKey
    }
}

/// One received datagram.
public struct TuyaUDPDatagram: Sendable, Equatable {
    public var sender: String
    public var data: Data

    public init(sender: String, data: Data) {
        self.sender = sender
        self.data = data
    }
}

/// Listens on UDP ports for a window and returns what arrived. The live
/// implementation binds real sockets; tests inject canned datagrams so no test
/// ever binds 6666 / 6667 / 7000.
public protocol TuyaUDPListening: Sendable {
    func collect(ports: [Int], windowSeconds: Double, maxDatagramBytes: Int) async -> [TuyaUDPDatagram]
}

/// Passive Tuya UDP discovery (tinytuya scanner.deviceScan's listening half and
/// udp_helper.decrypt_udp). Devices broadcast an encrypted JSON blob with their
/// id, address, version and product key; 3.1 plain, 3.3 AES-ECB, and 3.4 / 3.5
/// 6699 / AES-GCM frames all use the fixed UDP key.
public enum TuyaDiscovery {
    /// The key every Tuya device uses for its broadcasts: md5("yGAdlopoPVldABfn")
    /// (tinytuya udp_helper.udpkey, credited there to tuya-convert). A protocol
    /// mandate, not a secret.
    static let udpKey: [UInt8] = Array(Insecure.MD5.hash(data: Data("yGAdlopoPVldABfn".utf8)))

    private static let openBrace = UInt8(ascii: "{")
    private static let closeBrace = UInt8(ascii: "}")

    /// Listens for the configured window and returns one device per source
    /// address (the first broadcast from it wins, as in tinytuya).
    ///
    /// With a `prober` and `config.probe`, a discovery request goes out at the
    /// start of the window and again every interval, as tinytuya's scanner does.
    public static func scan(config: TuyaDiscoveryConfig,
                            listener: TuyaUDPListening = TuyaPOSIXUDPListener(),
                            prober: TuyaDiscoveryProbing? = nil) async -> [TuyaDiscoveredDevice] {
        var probing: Task<Void, Never>?
        if let prober = prober, let probe = config.probe {
            probing = Task {
                while !Task.isCancelled {
                    await prober.sendRound(port: probe.port)
                    try? await Task.sleep(nanoseconds: UInt64(max(probe.intervalSeconds, 0) * 1_000_000_000))
                }
            }
        }
        let datagrams = await listener.collect(ports: config.ports, windowSeconds: config.windowSeconds,
                                               maxDatagramBytes: config.maxDatagramBytes)
        probing?.cancel()
        var seen = Set<String>()
        var found: [TuyaDiscoveredDevice] = []
        for datagram in datagrams where !seen.contains(datagram.sender) {
            guard let device = decode([UInt8](datagram.data), from: datagram.sender) else { continue }
            seen.insert(datagram.sender)
            found.append(device)
        }
        return found
    }

    /// Decrypts one datagram and returns the device it announces, or nil for
    /// anything tinytuya would skip: undecryptable bytes, non-JSON, an app's
    /// own broadcast (`from == "app"`) or a payload without `gwId`.
    public static func decode(_ datagram: [UInt8], from sender: String) -> TuyaDiscoveredDevice? {
        guard let text = plaintext(of: datagram),
              let parsed = try? TuyaLocalValue.parse(text),
              let object = parsed.objectValue else { return nil }
        if object["from"]?.stringValue == "app" { return nil }
        guard let id = object["gwId"]?.stringValue else { return nil }
        return TuyaDiscoveredDevice(id: id, ip: sender, version: object["version"]?.stringValue,
                                    productKey: object["productKey"]?.stringValue)
    }

    // MARK: - decrypt_udp

    /// The JSON bytes inside a datagram (tinytuya udp_helper.decrypt_udp).
    static func plaintext(of data: [UInt8]) -> [UInt8]? {
        // Without a parsable header the whole datagram is bare AES-ECB.
        guard let header = try? TuyaLocalFraming.parseHeader(data, maxPayloadBytes: data.count) else {
            return try? TuyaLocalCrypto.ecbDecrypt(data, key: udpKey)
        }
        guard data.count >= header.totalLength else { return nil }
        switch header.kind {
        case .frame55AA: return plaintext55AA(data, header: header)
        case .frame6699: return plaintext6699(data, header: header)
        }
    }

    /// 55AA UDP frames carry a CRC32 trailer (not an HMAC): retcode, payload,
    /// crc, suffix. The CRC is not checked, as in tinytuya. The payload is the
    /// JSON itself (3.1) or its AES-ECB encryption (3.3).
    private static func plaintext55AA(_ data: [UInt8], header: TuyaLocalHeader) -> [UInt8]? {
        let trailer = TuyaLocalFrame.crc32Size + TuyaLocalFrame.suffixSize
        guard header.length >= TuyaLocalFrame.retcodeSize + trailer else { return nil }
        let start = TuyaLocalFrame.header55AA + TuyaLocalFrame.retcodeSize
        let payload = Array(data[start..<(header.totalLength - trailer)])
        if payload.first == openBrace && payload.last == closeBrace { return payload }
        return try? TuyaLocalCrypto.ecbDecrypt(payload, key: udpKey)
    }

    /// 6699 UDP frames (3.4 / 3.5 devices and apps): AES-GCM under the UDP key.
    /// A leading retcode is dropped only when the JSON follows it, then the app's
    /// trailing NULs are stripped.
    private static func plaintext6699(_ data: [UInt8], header: TuyaLocalHeader) -> [UInt8]? {
        let overhead = TuyaLocalCrypto.gcmIVSize + TuyaLocalCrypto.gcmTagSize
        guard header.length >= overhead else { return nil }
        let bodyStart = TuyaLocalFrame.header6699
        let ivEnd = bodyStart + TuyaLocalCrypto.gcmIVSize
        let tagStart = bodyStart + header.length - TuyaLocalCrypto.gcmTagSize
        guard var plain = try? TuyaLocalCrypto.gcmOpen(
            Array(data[ivEnd..<tagStart]), tag: Array(data[tagStart..<(tagStart + TuyaLocalCrypto.gcmTagSize)]),
            key: udpKey, iv: Array(data[bodyStart..<ivEnd]), aad: Array(data[4..<bodyStart])) else { return nil }
        let retcode = TuyaLocalFrame.retcodeSize
        if plain.first != openBrace, plain.count > retcode, plain[retcode] == openBrace {
            plain.removeFirst(retcode)
        }
        while plain.last == 0 { plain.removeLast() }
        return plain
    }
}
