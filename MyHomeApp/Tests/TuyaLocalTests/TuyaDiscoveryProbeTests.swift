import XCTest
@testable import TuyaLocal

/// The active discovery request, pinned to bytes tinytuya's own pack_message
/// produced (Fixtures/gen_probe.py), and the scan loop that sends it.
final class TuyaDiscoveryProbeTests: XCTestCase {
    private struct Golden {
        let address: String
        let iv: [UInt8]
        let frame: [UInt8]
    }

    private static let golden: Golden = {
        guard let url = Bundle.module.url(forResource: "discovery_probe", withExtension: "json", subdirectory: "Fixtures"),
              let data = FileManager.default.contents(atPath: url.path),
              let document = try? TuyaLocalValue.parse([UInt8](data)) else { fatalError("discovery_probe.json missing") }
        return Golden(address: document["address"].text, iv: document["ivHex"].bytes, frame: document["frameHex"].bytes)
    }()

    func testFrameMatchesTinytuyaBytes() throws {
        let frame = try TuyaDiscoveryProbeFrame.make(address: Self.golden.address, iv: Self.golden.iv)
        XCTAssertEqual(frame, Self.golden.frame)
    }

    func testSenderSendsOneFramePerInterfaceWithARandomIV() async {
        let sent = Locked<[(TuyaDiscoveryInterface, [UInt8], Int)]>([])
        let interfaces = [TuyaDiscoveryInterface(address: Self.golden.address, broadcast: "192.0.2.255"),
                          TuyaDiscoveryInterface(address: "198.51.100.4", broadcast: "198.51.100.255")]
        let iv = Self.golden.iv
        let sender = TuyaProbeSender(interfaces: { interfaces }, randomBytes: { _ in iv },
                                     transmit: { interface, frame, port in
            sent.mutate { $0.append((interface, frame, port)) }
            return true
        })
        await sender.sendRound(port: 7000)
        let rounds = sent.value
        XCTAssertEqual(rounds.map { $0.0 }, interfaces)
        XCTAssertEqual(rounds.map { $0.2 }, [7000, 7000])
        XCTAssertEqual(rounds[0].1, Self.golden.frame)
        XCTAssertNotEqual(rounds[1].1, Self.golden.frame, "the source address is part of the payload")
    }

    func testScanProbesWhileListeningAndNotWithoutConfig() async {
        let config = TuyaDiscoveryConfig(ports: [7000], windowSeconds: 0.25, maxDatagramBytes: 4048,
                                         probe: TuyaProbeConfig(port: 7000, intervalSeconds: 0.05))
        let prober = CountingProber()
        _ = await TuyaDiscovery.scan(config: config, listener: SleepingListener(seconds: 0.25), prober: prober)
        XCTAssertGreaterThanOrEqual(prober.rounds, 2)
        XCTAssertEqual(prober.ports.first, 7000)
        let passive = CountingProber()
        var noProbe = config
        noProbe.probe = nil
        _ = await TuyaDiscovery.scan(config: noProbe, listener: SleepingListener(seconds: 0.05), prober: passive)
        XCTAssertEqual(passive.rounds, 0)
    }
}

private final class CountingProber: TuyaDiscoveryProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var sentPorts: [Int] = []
    var rounds: Int { lock.lock(); defer { lock.unlock() }; return sentPorts.count }
    var ports: [Int] { lock.lock(); defer { lock.unlock() }; return sentPorts }

    func sendRound(port: Int) async {
        lock.lock(); sentPorts.append(port); lock.unlock()
    }
}

private struct SleepingListener: TuyaUDPListening {
    let seconds: Double

    func collect(ports: [Int], windowSeconds: Double, maxDatagramBytes: Int) async -> [TuyaUDPDatagram] {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        return []
    }
}

/// A value shared with `@Sendable` closures.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value { lock.lock(); defer { lock.unlock() }; return stored }

    func mutate(_ change: (inout Value) -> Void) {
        lock.lock(); change(&stored); lock.unlock()
    }
}
