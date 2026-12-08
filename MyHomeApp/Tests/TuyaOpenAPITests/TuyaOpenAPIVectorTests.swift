import Foundation
import XCTest
@testable import TuyaOpenAPI

/// Replays every tinytuya-generated case against the Swift client and compares
/// the requests it sends (method, URL, headers, body) byte for byte, then the result.
final class TuyaOpenAPIVectorTests: XCTestCase {
    private enum Outcome {
        case value(OAJSON)
        case failure(TuyaOpenAPIError)
        case crash
    }

    func testTokenFetch() async throws { try await run(prefix: "token_fetch") }
    func testLazyTokenThenCall() async throws { try await run(prefix: "lazy_token") }
    func testRoomEndpoints() async throws { try await run(prefix: "room_") }
    func testStatusCommandAndConnectStatus() async throws {
        for prefix in ["getstatus", "sendcommand", "getconnectstatus"] { try await run(prefix: prefix) }
    }
    func testRenameAndSpecifications() async throws {
        for prefix in ["rename", "specifications", "getdps", "getfunctions", "getproperties", "fetchspec"] {
            try await run(prefix: prefix)
        }
    }
    func testGenericCloudRequest() async throws { try await run(prefix: "cloudrequest") }
    func testTokenRenewal() async throws { try await run(prefix: "token_invalid") }
    func testTimers() async throws { try await run(prefix: "timers_") }
    func testRoster() async throws { try await run(prefix: "getdevices") }

    func testRegionHostsMatchTinytuya() throws {
        let config = Vectors.config
        let lookups = Vectors.document["regionLookups"]?.objectValue?.pairs ?? []
        XCTAssertGreaterThan(lookups.count, 8)
        for pair in lookups { XCTAssertEqual(config.host(forRegion: pair.key), pair.value.stringValue, "region \(pair.key)") }
    }

    func testEveryCaseIsCovered() {
        let covered = ["token_fetch", "getstatus", "sendcommand", "getconnectstatus", "rename", "specifications", "getdps",
                       "getfunctions", "getproperties", "fetchspec", "cloudrequest", "token_invalid", "timers_", "getdevices",
                       "lazy_token", "room_"]
        for entry in Vectors.cases {
            let name = entry["name"]?.stringValue ?? ""
            XCTAssertTrue(covered.contains { name.hasPrefix($0) }, "no test group for case \(name)")
        }
        XCTAssertGreaterThanOrEqual(Vectors.cases.count, 40)
    }

    // MARK: - Runner

    private func run(prefix: String) async throws {
        let selected = Vectors.cases.filter { ($0["name"]?.stringValue ?? "").hasPrefix(prefix) }
        XCTAssertFalse(selected.isEmpty, "no cases for \(prefix)")
        for entry in selected { try await replay(entry) }
    }

    private func replay(_ entry: OAJSON) async throws {
        let name = entry["name"]?.stringValue ?? "?"
        let op = entry["op"]?.stringValue ?? ""
        let args = entry["args"] ?? .null
        if op == "fetchspec" {
            let spec = TuyaOpenAPISpec.parse(entry["response"] ?? .null)
            let expected = entry["expect"]?["result"] ?? .null
            let got: OAJSON = spec.map { .object(OAObject([("spec", .object($0.spec)), ("codes", .object($0.codes))])) } ?? .null
            XCTAssertEqual(got, expected, name)
            return
        }
        let responses = (entry["responses"]?.arrayValue ?? []).map(ScriptedTransport.data(for:))
        let transport = ScriptedTransport(responses: responses)
        let client = try makeClient(transport: transport, region: entry["region"]?.stringValue ?? "us",
                                    deviceID: entry["deviceID"]?.stringValue,
                                    token: entry["initialToken"]?.stringValue, timeMs: Int64(entry["timeMs"]?.intValue ?? 0))
        let outcome = await execute(op, args, client)
        assertRequests(transport.requests, entry["requests"]?.arrayValue ?? [], name)
        XCTAssertEqual(transport.remaining, 0, "\(name): unused responses")
        if entry["raises"] != nil {
            if case .value = outcome { XCTFail("\(name): tinytuya raised but Swift returned a value") }
            return
        }
        let expect = entry["expect"] ?? .null
        if op == "connect" {
            let hasToken = await client.hasToken
            XCTAssertEqual(hasToken, expect["result"] != nil, name)
            if case .failure(let error) = outcome { XCTAssertEqual(error.errorDict, expect["error"], name) }
            return
        }
        switch outcome {
        case .value(let value):
            // cloudrequest hands back tinytuya's error dict as a value, like the original.
            XCTAssertEqual(value, expect["result"] ?? expect["error"], name)
        case .failure(let error):
            if expect["failed"] != nil {
                XCTAssertEqual(error.kind, .rawBody, name)
            } else {
                XCTAssertEqual(error.errorDict, expect["error"], name)
            }
        case .crash: XCTFail("\(name): unexpected outcome")
        }
    }

    private func execute(_ op: String, _ args: OAJSON, _ client: TuyaOpenAPIClient) async -> Outcome {
        let id = args["id"]?.stringValue ?? ""
        let category = args["category"]?.stringValue ?? ""
        let group = args["group"]?.stringValue ?? ""
        do {
            switch op {
            case "connect": try await client.connect(); return .value(.null)
            case "getstatus": return .value(try await client.getstatus(id))
            case "getfunctions": return .value(try await client.getfunctions(id))
            case "getproperties": return .value(try await client.getproperties(id))
            case "getdps": return .value(try await client.getdps(id))
            case "sendcommand": return .value(try await client.sendcommand(id, commands: args["commands"] ?? .null))
            case "getconnectstatus": return .value(.bool(try await client.getconnectstatus(id)))
            case "cloudrequest": return .value(try await client.cloudrequest(
                args["url"]?.stringValue ?? "", action: args["action"]?.stringValue, post: args["post"], query: query(args)))
            case "getdevices": return .value(.array(try await client.getdevices().map { .object($0) }))
            case "room_detail": return .value(try await client.deviceDetail(id) ?? .null)
            case "room_homes": return .value(try await client.userHomes(args["uid"]?.stringValue ?? "") ?? .null)
            case "room_rooms": return .value(try await client.homeRooms(args["home"]?.stringValue ?? "") ?? .null)
            case "room_devices":
                return .value(try await client.roomDevices(homeID: args["home"]?.stringValue ?? "",
                                                           roomID: args["room"]?.stringValue ?? "") ?? .null)
            case "timers_list": return .value(try await client.listTimers(id))
            case "timers_category": return .value(try await client.listTimers(id, category: category))
            case "timers_add": return .value(try await client.addTimer(id, body: args["body"] ?? .null))
            case "timers_update": return .value(try await client.updateTimerGroup(id, group: group, body: args["body"] ?? .null))
            case "timers_delete": return .value(try await client.deleteTimerGroup(id, category: category, group: group))
            case "timers_status":
                return .value(try await client.setTimerGroupStatus(id, category: category, group: group,
                                                                    status: args["status"]?.intValue ?? 1))
            default: return .crash
            }
        } catch let error as TuyaOpenAPIError {
            return .failure(error)
        } catch {
            return .crash
        }
    }

    private func query(_ args: OAJSON) -> TuyaOpenAPIQuery? {
        if let text = args["query_string"]?.stringValue { return .raw(text) }
        guard let object = args["query"]?.objectValue else { return nil }
        return .params(Dictionary(uniqueKeysWithValues: object.pairs.map { ($0.key, $0.value.stringValue ?? "") }))
    }

    private func assertRequests(_ sent: [URLRequest], _ expected: [OAJSON], _ name: String) {
        XCTAssertEqual(sent.count, expected.count, "\(name): request count")
        for (index, (request, want)) in zip(sent, expected).enumerated() {
            let label = "\(name)[\(index)]"
            XCTAssertEqual(request.httpMethod, want["method"]?.stringValue, "\(label) method")
            XCTAssertEqual(request.url?.absoluteString, want["url"]?.stringValue, "\(label) url")
            // URLRequest canonicalises "Content-type" to "Content-Type" (HTTP names are case-insensitive);
            // that is the only spelling difference, and the signature proves the signed string kept tinytuya's.
            var headers: [String: String] = [:]
            for pair in want["headers"]?.objectValue?.pairs ?? [] {
                headers[pair.key == "Content-type" ? "Content-Type" : pair.key] = pair.value.stringValue
            }
            XCTAssertEqual(request.allHTTPHeaderFields ?? [:], headers, "\(label) headers")
            XCTAssertEqual(request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? "", want["body"]?.stringValue ?? "",
                           "\(label) body")
            XCTAssertEqual(request.timeoutInterval, Vectors.config.requestTimeoutSeconds, "\(label) timeout")
        }
    }
}
