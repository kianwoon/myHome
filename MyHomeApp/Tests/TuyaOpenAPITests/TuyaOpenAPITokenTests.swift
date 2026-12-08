import Foundation
import Network
import XCTest
@testable import TuyaOpenAPI

/// Token lifecycle under concurrency and failure, and the real URLSession wire format.
final class TuyaOpenAPITokenTests: XCTestCase {
    /// Answers by route: a token request gets a token, anything else a status reply.
    /// Yields before replying so concurrent callers genuinely overlap.
    private final class RoutingTransport: TuyaOpenAPITransport, @unchecked Sendable {
        private let lock = NSLock()
        private var tokenRequests = 0
        private var failTokenCalls: Int
        private var all: [URLRequest] = []

        init(failTokenCalls: Int = 0) { self.failTokenCalls = failTokenCalls }

        var tokenRequestCount: Int { lock.lock(); defer { lock.unlock() }; return tokenRequests }
        var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return all }

        func send(_ request: URLRequest) async throws -> Data {
            try await Task.sleep(nanoseconds: 20_000_000)
            return reply(to: request)
        }

        private func reply(to request: URLRequest) -> Data {
            lock.lock()
            defer { lock.unlock() }
            all.append(request)
            if request.url?.path.hasSuffix("/token") == true {
                tokenRequests += 1
                if failTokenCalls > 0 {
                    failTokenCalls -= 1
                    return Data(#"{"success": false, "msg": "clientId is invalid", "code": 1004}"#.utf8)
                }
                return Data(#"{"result": {"access_token": "fresh"}, "success": true}"#.utf8)
            }
            return Data(#"{"result": [], "success": true}"#.utf8)
        }
    }

    func testConcurrentFirstCallsShareOneTokenFetch() async throws {
        let transport = RoutingTransport()
        let api = try makeClient(transport: transport)
        async let first = api.getstatus("dev1")
        async let second = api.getstatus("dev2")
        async let third = api.getconnectstatusOrStatus("dev3")
        _ = try await (first, second, third)
        XCTAssertEqual(transport.tokenRequestCount, 1)
        let withToken = transport.requests.filter { $0.url?.path.hasSuffix("/token") != true }
        XCTAssertEqual(withToken.count, 3)
        XCTAssertTrue(withToken.allSatisfy { $0.value(forHTTPHeaderField: "access_token") == "fresh" })
    }

    func testFailedFirstFetchIsRetriedByTheNextCall() async throws {
        let transport = RoutingTransport(failTokenCalls: 1)
        let api = try makeClient(transport: transport)
        do {
            _ = try await api.getstatus("dev")
            XCTFail("first call should fail with the token error")
        } catch let error as TuyaOpenAPIError {
            XCTAssertEqual(error.number, TuyaOpenAPIErrorNumber.cloudToken)
            XCTAssertEqual(error.serverMessage, "clientId is invalid")
        }
        let status = try await api.getstatus("dev")
        XCTAssertTrue(status.isSuccess)
        XCTAssertEqual(transport.tokenRequestCount, 2)
    }

    func testTransportFailureOnFirstUseSurfacesAsTransportError() async throws {
        let transport = ScriptedTransport(responses: [])
        transport.failWith = URLError(.notConnectedToInternet)
        let api = try makeClient(transport: transport)
        do {
            _ = try await api.getstatus("dev")
            XCTFail("expected failure")
        } catch let error as TuyaOpenAPIError {
            XCTAssertEqual(error.kind, .transport)
            XCTAssertEqual(error.serverCode, String(URLError.notConnectedToInternet.rawValue))
        }
    }

    func testRenewalFailureLeavesNoTokenAndNextCallRefetches() async throws {
        let transport = ScriptedTransport(responses: [
            Data(#"{"code": 1010, "msg": "token invalid", "success": false}"#.utf8),
            Data(#"{"success": false, "msg": "sign invalid"}"#.utf8),
            Data(#"{"result": {"access_token": "again"}, "success": true}"#.utf8),
            Data(#"{"result": [], "success": true}"#.utf8)
        ])
        let api = try makeClient(transport: transport, token: "stale")
        do {
            _ = try await api.getstatus("dev")
            XCTFail("expected failure")
        } catch let error as TuyaOpenAPIError {
            XCTAssertEqual(error.kind, .tinytuya)
            XCTAssertEqual(error.number, TuyaOpenAPIErrorNumber.cloud)
        }
        let afterFailure = await api.hasToken
        XCTAssertFalse(afterFailure)
        _ = try await api.getstatus("dev")
        XCTAssertEqual(transport.requests.last?.value(forHTTPHeaderField: "access_token"), "again")
    }

    // MARK: Wire format through the real URLSession transport

    /// Captures one raw HTTP request on loopback, answers it, and returns the request text.
    private func captureRequest(_ send: @escaping (URL) async throws -> Void) async throws -> String {
        let listener = try NWListener(using: .tcp, on: .any)
        let captured = Captured()
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            func pump() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, error in
                    if let data = data { captured.append(data) }
                    if captured.complete || error != nil {
                        let reply = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
                        connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    } else {
                        pump()
                    }
                }
            }
            pump()
        }
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 5)
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port?.rawValue)
        try await send(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/v1.0/devices/dev001")))
        return captured.text
    }

    private final class Captured: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ more: Data) { lock.lock(); data.append(more); lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
        var complete: Bool {
            let raw = text
            guard let split = raw.range(of: "\r\n\r\n") else { return false }
            let head = raw[..<split.lowerBound].lowercased()
            let length = head.components(separatedBy: "\r\n").compactMap { line -> Int? in
                line.hasPrefix("content-length:") ? Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) : nil
            }.first ?? 0
            return raw[split.upperBound...].utf8.count >= length
        }
    }

    func testPutBodyGoesOutWithoutADefaultContentType() async throws {
        let raw = try await captureRequest { url in
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            request.httpBody = Data(#"{"name": "Lamp"}"#.utf8)
            _ = try await TuyaOpenAPIURLSessionTransport().send(request)
        }
        XCTAssertTrue(raw.hasPrefix("PUT /v1.0/devices/dev001 HTTP/1.1"), raw)
        XCTAssertTrue(raw.hasSuffix(#"{"name": "Lamp"}"#), raw)
        let headerNames = raw.components(separatedBy: "\r\n").compactMap { $0.split(separator: ":", maxSplits: 1).first?.lowercased() }
        XCTAssertFalse(headerNames.contains("content-type"), "URLSession added a default Content-Type: \(raw)")
    }
}

extension TuyaOpenAPIClient {
    /// A third concurrent path through the same token gate, for the concurrency test.
    fileprivate func getconnectstatusOrStatus(_ id: String) async throws -> OAJSON { try await getstatus(id) }
}
