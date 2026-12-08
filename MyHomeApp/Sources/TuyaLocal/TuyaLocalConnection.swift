import Foundation
import Network

/// Why the transport stopped. The device maps these to tinytuya numbers.
public enum TuyaLocalTransportError: Error, Sendable, Equatable {
    /// No TCP connection within the connect timeout.
    case connectTimedOut
    /// The connection was refused or failed.
    case connectFailed
    /// No bytes within the read timeout.
    case readTimedOut
    /// The peer closed the connection or a read/write failed.
    case closed
}

/// One open TCP connection to a device.
public protocol TuyaLocalConnection: Sendable {
    func send(_ data: Data) async throws
    /// Returns exactly `count` bytes, or throws `readTimedOut` / `closed`.
    func receive(exactly count: Int) async throws -> Data
    func close()
}

/// Opens connections. The default is Network.framework; tests inject a script.
public protocol TuyaLocalConnector: Sendable {
    func connect(host: String, port: Int, config: TuyaLocalConfig) async throws -> TuyaLocalConnection
}

/// Resumes a continuation at most once across the handler and timer races.
final class TuyaLocalOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}

/// NWConnection-backed connector: TCP with TCP_NODELAY, no TLS.
public struct TuyaLocalNetworkConnector: TuyaLocalConnector {
    public init() {}

    public func connect(host: String, port: Int, config: TuyaLocalConfig) async throws -> TuyaLocalConnection {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0, port <= Int(UInt16.max) else {
            throw TuyaLocalTransportError.connectFailed
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort,
                                      using: NWParameters(tls: nil, tcp: tcp))
        let queue = DispatchQueue(label: "TuyaLocal.connection")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = TuyaLocalOnce()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { continuation.resume() }
                case .failed, .waiting, .cancelled:
                    // A refused or unroutable connect parks in .waiting; give
                    // it up at once (tinytuya: any connect exception is 901).
                    once.run {
                        connection.cancel()
                        continuation.resume(throwing: TuyaLocalTransportError.connectFailed)
                    }
                default:
                    break
                }
            }
            queue.asyncAfter(deadline: .now() + config.connectTimeoutSeconds) {
                once.run {
                    connection.cancel()
                    continuation.resume(throwing: TuyaLocalTransportError.connectTimedOut)
                }
            }
            connection.start(queue: queue)
        }
        connection.stateUpdateHandler = nil
        return TuyaLocalNetworkConnection(connection: connection, queue: queue,
                                          readTimeoutSeconds: config.readTimeoutSeconds)
    }
}

final class TuyaLocalNetworkConnection: TuyaLocalConnection, @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let readTimeoutSeconds: Double

    init(connection: NWConnection, queue: DispatchQueue, readTimeoutSeconds: Double) {
        self.connection = connection
        self.queue = queue
        self.readTimeoutSeconds = readTimeoutSeconds
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if error == nil {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: TuyaLocalTransportError.closed)
                }
            })
        }
    }

    func receive(exactly count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            let once = TuyaLocalOnce()
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                once.run {
                    if error == nil, let data = data, data.count == count {
                        continuation.resume(returning: data)
                    } else {
                        continuation.resume(throwing: TuyaLocalTransportError.closed)
                    }
                }
            }
            // A timed-out read leaves its receive armed, so the exchange must
            // end there: the device never reads again after readTimedOut.
            queue.asyncAfter(deadline: .now() + readTimeoutSeconds) {
                once.run { continuation.resume(throwing: TuyaLocalTransportError.readTimedOut) }
            }
        }
    }

    func close() {
        connection.cancel()
    }
}

/// Reads one whole frame off a connection, resynchronising on the prefix like
/// XenonDevice._receive: read the smallest possible frame, drop bytes until a
/// 55AA or 6699 prefix is at the start, then read the rest by the header length.
enum TuyaLocalFrameReader {
    /// Smallest frame of either format, computed as tinytuya does: a 55AA
    /// header + return code + CRC + footer, or a 6699 header + IV + return
    /// code + tag + footer.
    static var minimumFrameLength: Int {
        min(TuyaLocalFrame.header55AA + TuyaLocalFrame.retcodeSize + TuyaLocalFrame.crc32Size
                + TuyaLocalFrame.suffixSize,
            TuyaLocalFrame.header6699 + TuyaLocalCrypto.gcmIVSize + TuyaLocalFrame.retcodeSize
                + TuyaLocalCrypto.gcmTagSize + TuyaLocalFrame.suffixSize)
    }

    static func readFrame(from connection: TuyaLocalConnection, maxPayloadBytes: Int) async throws -> [UInt8] {
        let minimum = minimumFrameLength
        var data = [UInt8](try await connection.receive(exactly: minimum))
        while true {
            let offset = firstPrefixOffset(in: data)
            if offset == 0 { break }
            if let offset = offset {
                data = Array(data[offset...])
            } else {
                data = Array(data.suffix(TuyaLocalFrame.prefix55AA.count - 1))
            }
            data += [UInt8](try await connection.receive(exactly: minimum - data.count))
        }
        let header = try TuyaLocalFraming.parseHeader(data, maxPayloadBytes: maxPayloadBytes)
        if header.totalLength > data.count {
            data += [UInt8](try await connection.receive(exactly: header.totalLength - data.count))
        }
        return data
    }

    /// The earliest offset of either prefix, or nil.
    private static func firstPrefixOffset(in data: [UInt8]) -> Int? {
        let width = TuyaLocalFrame.prefix55AA.count
        guard data.count >= width else { return nil }
        for index in 0...(data.count - width) {
            let window = Array(data[index..<(index + width)])
            if window == TuyaLocalFrame.prefix55AA || window == TuyaLocalFrame.prefix6699 { return index }
        }
        return nil
    }
}
