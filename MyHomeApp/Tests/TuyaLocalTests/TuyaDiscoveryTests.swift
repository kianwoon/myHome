import Darwin
import XCTest
@testable import TuyaLocal

/// Datagrams from Fixtures/gen_discovery.py: built by tinytuya's pack_message,
/// "expected" is what tinytuya.decrypt_udp + the scanner derive from the bytes.
final class TuyaDiscoveryTests: XCTestCase {
    private struct Case {
        let name: String
        let sender: String
        let data: [UInt8]
        let expected: TuyaDiscoveredDevice?
    }

    private static let cases: [Case] = {
        guard let url = Bundle.module.url(forResource: "discovery", withExtension: "json", subdirectory: "Fixtures"),
              let data = FileManager.default.contents(atPath: url.path),
              let document = try? TuyaLocalValue.parse([UInt8](data)) else { fatalError("discovery.json missing") }
        return document["cases"].items.map { item in
            let sender = item["sender"].text
            let expected = item["expected"].objectValue.map { _ in
                TuyaDiscoveredDevice(id: item["expected"]["id"].text, ip: sender,
                                     version: item["expected"]["version"].stringValue,
                                     productKey: item["expected"]["productKey"].stringValue)
            }
            return Case(name: item["name"].text, sender: sender, data: item["hex"].bytes, expected: expected)
        }
    }()

    func testEveryGoldenDatagramDecodesLikeTinytuya() {
        XCTAssertGreaterThanOrEqual(Self.cases.count, 10)
        for item in Self.cases {
            XCTAssertEqual(TuyaDiscovery.decode(item.data, from: item.sender), item.expected, item.name)
        }
    }

    func testFixtureCoversEveryFramingAndBothOutcomes() {
        let names = Self.cases.map(\.name).joined(separator: "|")
        for needed in ["55AA", "AES-ECB", "6699", "return code", "NULs", "app broadcast", "tampered"] {
            XCTAssertTrue(names.contains(needed), needed)
        }
        XCTAssertTrue(Self.cases.contains { $0.expected != nil })
        XCTAssertTrue(Self.cases.contains { $0.expected == nil })
    }

    func testIPComesFromTheSenderNotThePayload() {
        // The payload says 192.0.2.10; the datagram came from another address.
        let item = Self.cases[0]
        XCTAssertEqual(TuyaDiscovery.decode(item.data, from: "192.0.2.77")?.ip, "192.0.2.77")
    }

    func testTruncatedAndEmptyDatagramsAreSkipped() {
        for item in Self.cases {
            XCTAssertNil(TuyaDiscovery.decode(Array(item.data.dropLast(3)), from: item.sender), item.name)
        }
        XCTAssertNil(TuyaDiscovery.decode([], from: "192.0.2.1"))
    }

    func testScanKeepsTheFirstBroadcastPerSourceAndSkipsNoise() async {
        let good = Self.cases[0]
        let v35 = Self.cases[4]
        let noise = Self.cases[9]
        let listener = FakeListener(datagrams: [
            TuyaUDPDatagram(sender: "192.0.2.10", data: Data(good.data)),
            TuyaUDPDatagram(sender: "192.0.2.10", data: Data(v35.data)),
            TuyaUDPDatagram(sender: "192.0.2.11", data: Data(noise.data)),
            TuyaUDPDatagram(sender: "192.0.2.12", data: Data(v35.data))
        ])
        let config = TuyaDiscoveryConfig(ports: [6666, 6667, 7000], windowSeconds: 0.5, maxDatagramBytes: 4048)
        let found = await TuyaDiscovery.scan(config: config, listener: listener)
        XCTAssertEqual(found.map(\.ip), ["192.0.2.10", "192.0.2.12"])
        XCTAssertEqual(found.map(\.version), ["3.1", "3.5"])
        XCTAssertEqual(listener.requested?.ports, [6666, 6667, 7000])
        XCTAssertEqual(listener.requested?.window, 0.5)
    }
}

/// The real BSD-socket listener, on a high loopback-reachable port (never a
/// Tuya port), receiving a datagram sent from this process.
final class TuyaPOSIXUDPListenerTests: XCTestCase {
    func testCollectsADatagramSentDuringTheWindow() async throws {
        let port = 47_000 + Int.random(in: 0..<1000)
        let payload = Data([1, 2, 3, 4])
        let sender = Task.detached {
            try? await Task.sleep(nanoseconds: 200_000_000)
            let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
            defer { close(descriptor) }
            var peer = sockaddr_in()
            peer.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            peer.sin_family = sa_family_t(AF_INET)
            peer.sin_port = in_port_t(UInt16(port)).bigEndian
            peer.sin_addr.s_addr = inet_addr("127.0.0.1")
            _ = payload.withUnsafeBytes { bytes in
                withUnsafePointer(to: &peer) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(descriptor, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
        let received = await TuyaPOSIXUDPListener().collect(ports: [port], windowSeconds: 0.8, maxDatagramBytes: 64)
        await sender.value
        XCTAssertEqual(received, [TuyaUDPDatagram(sender: "127.0.0.1", data: payload)])
    }

    func testAnUnbindablePortIsSkippedNotFatal() async {
        let received = await TuyaPOSIXUDPListener().collect(ports: [0, 70_000, -1], windowSeconds: 0.05, maxDatagramBytes: 64)
        XCTAssertTrue(received.isEmpty)
    }
}

private final class FakeListener: TuyaUDPListening, @unchecked Sendable {
    let datagrams: [TuyaUDPDatagram]
    private(set) var requested: (ports: [Int], window: Double)?

    init(datagrams: [TuyaUDPDatagram]) { self.datagrams = datagrams }

    func collect(ports: [Int], windowSeconds: Double, maxDatagramBytes: Int) async -> [TuyaUDPDatagram] {
        requested = (ports, windowSeconds)
        return datagrams
    }
}
