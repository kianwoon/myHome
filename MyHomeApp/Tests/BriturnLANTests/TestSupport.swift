import Foundation
import XCTest
@testable import BriturnLAN

typealias JSON = [String: Any]

/// Golden vectors generated from bridge.py by Fixtures/gen_vectors.py.
enum Vectors {
    static let document: JSON = {
        let path = ProcessInfo.processInfo.environment["BRITURNLAN_VECTORS"]
            ?? Bundle.module.url(forResource: "vectors", withExtension: "json", subdirectory: "Fixtures")?.path
        guard let path = path, let data = FileManager.default.contents(atPath: path),
              let parsed = (try? JSONSerialization.jsonObject(with: data)) as? JSON else {
            fatalError("vectors.json missing or unparsable")
        }
        return parsed
    }()

    static func list(_ key: String) -> [JSON] { document[key] as! [JSON] }
    static func section(_ key: String) -> JSON { document[key] as! JSON }
}

func bytes(hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        out.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return out
}

func hex(_ data: [UInt8]) -> String { data.map { String(format: "%02x", $0) }.joined() }

/// A JSON number as Double (the fixtures mix Int and Double literals).
func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

func entry(_ json: JSON) -> BriturnTimerEntry {
    BriturnTimerEntry(time: json["time"] as? String, days: json["days"] as? [String],
                      action: json["action"] as? String, r: json["r"] as? Int,
                      g: json["g"] as? Int, b: json["b"] as? Int)
}

func slot(_ json: JSON) -> BriturnTimerSlot {
    BriturnTimerSlot(active: json["active"] as! Bool, paused: json["paused"] as? Bool,
                     time: json["time"] as? String, days: json["days"] as! [String],
                     action: json["action"] as? String, r: json["r"] as? Int,
                     g: json["g"] as? Int, b: json["b"] as? Int)
}

/// A socket of `type` bound to 127.0.0.1 on an ephemeral port.
func bindLoopback(type: Int32) -> (fd: Int32, port: UInt16) {
    let fd = socket(AF_INET, type, 0)
    var addr = BriturnSockets.address("127.0.0.1", port: 0)!
    _ = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    var bound = sockaddr_in()
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &bound) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) }
    }
    return (fd, UInt16(bigEndian: bound.sin_port))
}

/// A local TCP server on 127.0.0.1 (ephemeral port) that plays a Zengge bulb: it answers the
/// state, E0 and legacy timer queries with canned bytes and records every other write.
final class FakeBulb: @unchecked Sendable {
    private let lock = NSLock()
    private let listener: Int32
    private var stateFrame: [UInt8]?
    private var e0Table: [UInt8]?
    private var legacyTable: [UInt8]?
    private var received: [(sequence: Int, bytes: [UInt8])] = []
    /// Turns the E0 table and a write into the table the bulb then holds; nil = writes change nothing.
    private var storing: (([UInt8], [UInt8]) -> [UInt8])?
    let port: UInt16

    init() {
        let bound = bindLoopback(type: SOCK_STREAM)
        listener = bound.fd
        port = bound.port
        listen(listener, 32)
        let fd = listener
        Thread.detachNewThread { [unowned self] in self.acceptLoop(fd) }
    }

    deinit { close(listener) }

    func serve(state: [UInt8]?, e0: [UInt8]? = nil, legacy: [UInt8]? = nil) {
        lock.lock(); defer { lock.unlock() }
        stateFrame = state
        e0Table = e0
        legacyTable = legacy
        received = []
    }

    func store(_ rule: @escaping ([UInt8], [UInt8]) -> [UInt8]) {
        lock.lock(); defer { lock.unlock() }
        storing = rule
    }

    var writes: [[UInt8]] {
        lock.lock(); defer { lock.unlock() }
        // Ordered by accept sequence: threads finish in any order.
        return received.sorted { $0.sequence < $1.sequence }.map { $0.bytes }
    }

    /// Wait until `count` writes arrived (a connection records on EOF, after the client returned).
    func writes(count: Int, timeout: TimeInterval = 2) -> [[UInt8]] {
        let deadline = Date().addingTimeInterval(timeout)
        while writes.count < count && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        Thread.sleep(forTimeInterval: 0.02)
        return writes
    }

    private func acceptLoop(_ fd: Int32) {
        var sequence = 0
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { return }
            sequence += 1
            let number = sequence
            Thread.detachNewThread { [unowned self] in self.handle(client, sequence: number) }
        }
    }

    private func handle(_ client: Int32, sequence: Int) {
        defer { close(client) }
        var buffer: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 4096)
        var answered = false
        while true {
            let count = recv(client, &chunk, chunk.count, 0)
            if count <= 0 { break }
            buffer += chunk[0..<count]
            if answered { continue }
            lock.lock()
            let reply: [UInt8]??
            switch buffer {
            case BriturnWire.query: reply = .some(stateFrame)
            case BriturnWire.e0Query: reply = .some(e0Table)
            case BriturnWire.legacyGetTimers: reply = .some(legacyTable)
            default: reply = nil
            }
            lock.unlock()
            if let reply = reply {
                answered = true
                if let payload = reply { _ = send(client, payload, payload.count, 0) } else { return }
            }
        }
        if !answered && !buffer.isEmpty {
            lock.lock()
            received.append((sequence, buffer))
            if let storing, let table = e0Table { e0Table = storing(table, buffer) }
            lock.unlock()
        }
    }
}

/// A UDP responder on 127.0.0.1 standing in for the bulbs' discovery listener.
final class FakeDiscoveryResponder: @unchecked Sendable {
    private var fd: Int32
    let port: UInt16
    private let lock = NSLock()
    private var probes: [[UInt8]] = []

    init(replies: [String]) {
        let bound = bindLoopback(type: SOCK_DGRAM)
        fd = bound.fd
        port = bound.port
        let socketFD = fd
        Thread.detachNewThread { [unowned self] in self.loop(socketFD, replies) }
    }

    deinit { close(fd) }

    var receivedProbes: [[UInt8]] {
        lock.lock(); defer { lock.unlock() }
        return probes
    }

    private func loop(_ fd: Int32, _ replies: [String]) {
        var buffer = [UInt8](repeating: 0, count: 256)
        while true {
            var peer = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &peer) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &size) }
            }
            if count < 0 { return }
            lock.lock(); probes.append(Array(buffer[0..<count])); lock.unlock()
            for reply in replies {
                let payload = Array(reply.utf8)
                _ = withUnsafePointer(to: &peer) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, payload, payload.count, 0, $0, size)
                    }
                }
            }
        }
    }
}

/// Test timings only; the host supplies the real ones. Ports come from the fakes.
func testConfig(tcpPort: UInt16, discoveryPort: UInt16 = 1, probe: String = "TEST-PROBE") -> BriturnLANConfig {
    BriturnLANConfig(
        discoveryPort: discoveryPort, discoveryProbe: probe, broadcastAddresses: ["127.0.0.1"],
        discoveryWindow: 0.8, discoveryReprobeInterval: 0.3, discoveryPollInterval: 0.1,
        discoveryReceiveBytes: 1024, tcpPort: tcpPort, exchangeAttempts: 2, exchangeTimeout: 1, stateReceiveBytes: 64,
        firmwareReadAttempts: 1, firmwareReadTimeout: 1, readbackDelay: 0.03,
        timerConnectTimeout: 1, timerReceiveTimeout: 0.2, timerReadWindow: 1, timerReceiveBytes: 160,
        timerFrameGap: 0.01, timerSettleDelay: 0.03, scheduleReadAttempts: 3, scheduleRetryGap: 0.01,
        groupChunkSize: 6, groupRetryDelay: 0.01)
}
