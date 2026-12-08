import Foundation

/// Sends one prepared request. Injectable so tests never touch the network.
public protocol TuyaHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> Data
}

/// Wall clock, injectable so request times and session ages are testable.
public protocol TuyaClock: Sendable {
    /// Unix time in seconds.
    func now() -> TimeInterval
}

public struct TuyaSystemClock: TuyaClock {
    public init() {}
    public func now() -> TimeInterval { Date().timeIntervalSince1970 }
}

/// URLSession-backed transport. Uses an ephemeral session by default so no
/// cookies, cache or credentials persist; failures are reduced to an error
/// class because URLError's failing URL carries the sid and signature.
public struct TuyaURLSessionTransport: TuyaHTTPTransport {
    private let session: URLSession

    public init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> Data {
        do {
            let (data, _) = try await session.data(for: request)
            return data
        } catch let error as URLError where error.code == .timedOut {
            throw TuyaCloudError(code: "TIMEOUT", number: TuyaErrorNumber.timeout)
        } catch {
            throw TuyaCloudError(code: "CONNECT_ERROR", number: TuyaErrorNumber.connect)
        }
    }
}
