import Foundation

/// Sends one prepared request and returns the reply body. Injectable so tests
/// never touch the network. tinytuya looks only at the body text, never at the
/// HTTP status, so neither does this.
public protocol TuyaOpenAPITransport: Sendable {
    func send(_ request: URLRequest) async throws -> Data
}

/// Wall clock in Unix milliseconds (tinytuya's `int(time.time()*1000)`),
/// injectable so signatures are reproducible in tests.
public protocol TuyaOpenAPIClock: Sendable {
    func nowMilliseconds() -> Int64
}

public struct TuyaOpenAPISystemClock: TuyaOpenAPIClock {
    public init() {}
    public func nowMilliseconds() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }
}

/// URLSession-backed transport. An ephemeral session keeps no cookies, cache or
/// credentials; a failure is reduced to its error class when it is wrapped,
/// because a URLError's text carries the signed URL.
public struct TuyaOpenAPIURLSessionTransport: TuyaOpenAPITransport {
    private let session: URLSession

    public init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> Data {
        let (data, _) = try await session.data(for: request)
        return data
    }
}
