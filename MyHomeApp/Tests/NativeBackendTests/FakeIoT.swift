import Foundation
@testable import TuyaOpenAPI

/// A scripted Tuya IoT Core transport: no socket, no real host. A request is
/// answered by the first route whose method matches and whose URL contains the
/// route's needle (register the more specific route first); a route's replies
/// are served in order and the last one repeats. A token request is always
/// answered with a fake token. Every request is recorded.
final class FakeIoT: TuyaOpenAPITransport, @unchecked Sendable {
    struct Call: Equatable {
        let method: String
        let url: String
        let body: String
    }

    private struct Route {
        let method: String
        let needle: String
        var replies: [Data]
    }

    static let fakeToken = "fake-token"
    static let tokenReply = #"{"result": {"access_token": "\#(fakeToken)"}, "success": true}"#
    static let noRoute = #"{"success": false, "msg": "no route", "code": 404}"#

    private let lock = NSLock()
    private var routes: [Route] = []
    private var recorded: [Call] = []
    /// The token request's answer (a failure here is how a wrong key or secret looks).
    var tokenText = FakeIoT.tokenReply
    /// When set, every request throws it, the way a dead network does.
    var failWith: Error?

    func route(_ method: String, _ needle: String, _ replies: String...) {
        lock.lock()
        defer { lock.unlock() }
        routes.append(Route(method: method, needle: needle, replies: replies.map { Data($0.utf8) }))
    }

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    /// Requests other than the token fetch, optionally narrowed to a method and URL part.
    func calls(_ method: String? = nil, _ needle: String? = nil) -> [Call] {
        calls.filter { call in
            !call.url.contains("/token") && (method.map { call.method == $0 } ?? true)
                && (needle.map { call.url.contains($0) } ?? true)
        }
    }

    var tokenRequests: Int { calls.filter { $0.url.contains("/token") }.count }

    func send(_ request: URLRequest) async throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        let url = request.url?.absoluteString ?? ""
        let method = request.httpMethod ?? ""
        recorded.append(Call(method: method, url: url, body: String(decoding: request.httpBody ?? Data(), as: UTF8.self)))
        if let failure = failWith { throw failure }
        if url.contains("/token") { return Data(tokenText.utf8) }
        guard let index = routes.firstIndex(where: { $0.method == method && url.contains($0.needle) }) else {
            return Data(Self.noRoute.utf8)
        }
        let reply = routes[index].replies[0]
        if routes[index].replies.count > 1 { routes[index].replies.removeFirst() }
        return reply
    }
}
