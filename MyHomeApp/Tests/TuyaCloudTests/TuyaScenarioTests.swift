import Foundation
import XCTest
@testable import TuyaCloud

/// Replays whole client flows recorded from appapi.py: every request's url and
/// body, the mapped result or error code, and the resulting session.
final class TuyaScenarioTests: XCTestCase {
    func testNormalisationMatchesPython() throws {
        let vector = Vectors.document["normalise"]
        let entries = TuyaTimerEntry.normalise(vector["timerBeans"])
        XCTAssertEqual(try encodeToJSON(entries), vector["timerEntries"])
        XCTAssertEqual(entries.first?.groups.first?.timers.first?.functions.map { $0.code }, ["1", "20"])
        XCTAssertEqual(try encodeToJSON(TuyaProductSpec.normalise(vector["schema"].items)),
                       vector["schemaResult"])
    }

    func testScenariosMatchPython() async throws {
        let scenarios = Vectors.document["scenarios"].items
        XCTAssertGreaterThan(scenarios.count, 20)
        for scenario in scenarios {
            try await replay(scenario)
        }
    }

    private func replay(_ scenario: TuyaJSON) async throws {
        let name = scenario["name"].text
        let transport = ScriptedTransport(
            responses: scenario["responses"].items.map { ScriptedTransport.data(for: $0) })
        let client = try makeClient(password: scenario["password"].text, transport: transport)
        if let sid = scenario["sid"].stringValue {
            let savedAt = scenario["savedAt"].intValue ?? Int(Vectors.fixedTime)
            await client.restoreSession(sid: sid, at: "at-old-fake", savedAt: TimeInterval(savedAt))
        }

        var result: TuyaJSON = .null
        var errorCode: TuyaJSON = .null
        do {
            result = try await dispatch(client, scenario["call"])
        } catch let error as TuyaCloudError {
            errorCode = .string(error.code)
            XCTAssertEqual(error.description, error.code, name)
        }

        let expected = scenario["expected"]
        XCTAssertEqual(errorCode, expected["error"], name)
        XCTAssertEqual(result, expected["result"], name)
        let sent = transport.requests
        let wanted = expected["requests"].items
        XCTAssertEqual(sent.count, wanted.count, name)
        for (request, want) in zip(sent, wanted) {
            XCTAssertEqual(request.url?.absoluteString, want["url"].text, name)
            XCTAssertEqual(request.httpBody.map { String(decoding: $0, as: UTF8.self) },
                           want["body"].stringValue, name)
        }
        XCTAssertEqual(transport.remaining, 0, name + ": unused scripted responses")
        let state = await client.sessionState()
        let session: TuyaJSON = state.map {
            .object(TuyaJSONObject([
                ("sid", .string($0.sid)),
                ("at", $0.at.map { .string($0) } ?? .null),
                ("savedAt", .int($0.savedAt))
            ]))
        } ?? .null
        XCTAssertEqual(session, expected["session"], name)
    }

    /// Runs one recorded call and renders its result like the Python script.
    private func dispatch(_ client: TuyaCloudClient, _ call: TuyaJSON) async throws -> TuyaJSON {
        let args = call["args"]
        let deviceId = args["deviceId"].text
        switch call["method"].text {
        case "getdevices":
            return try encodeToJSON(try await client.devices())
        case "login":
            try await client.login()
            return .null
        case "send_email_code":
            try await client.sendEmailCode()
            return .null
        case "login_with_code":
            try await client.login(withCode: args["code"].text)
            return .null
        case "device_status":
            return .object(try await client.deviceStatus(deviceId: deviceId))
        case "publish_dps":
            try await client.publishDPS(deviceId: deviceId, dps: args["dps"].objectValue ?? TuyaJSONObject())
            return .bool(true)
        case "rename_device":
            try await client.renameDevice(deviceId: deviceId, name: args["name"].text)
            return .bool(true)
        case "device_online":
            return try encodeToJSON(try await client.deviceOnline())
        case "room_map":
            return try encodeToJSON(try await client.roomMap())
        case "product_specs":
            return try encodeToJSON(try await client.productSpecs(
                productIds: args["productIds"].items.map { $0.text }))
        case "dp_last_change":
            return try encodeToJSON(try await client.dpLastChange(
                deviceId: deviceId, dpId: args["dpId"].text,
                lookbackSeconds: args["lookbackSeconds"].intValue ?? 0, limit: args["limit"].intValue ?? 0))
        case "timer_list":
            return try encodeToJSON(try await client.timerList(
                deviceId: deviceId, category: args["category"].stringValue))
        case "timer_add":
            let body = try decodeFromJSON(TuyaTimerBody.self, args["body"])
            let groupId = try await client.timerAdd(deviceId: deviceId, body: body)
            return .object(TuyaJSONObject([("group_id", .string(groupId))]))
        case "timer_update":
            return try await client.timerUpdate(
                deviceId: deviceId, groupId: args["groupId"].text, category: args["category"].text,
                body: try decodeFromJSON(TuyaTimerBody.self, args["body"]))
        case "timer_remove":
            return try await client.timerRemove(
                deviceId: deviceId, category: args["category"].text, groupId: args["groupId"].text)
        case "timer_status_update":
            return try await client.timerStatusUpdate(
                deviceId: deviceId, groupId: args["groupId"].text, category: args["category"].text,
                enabled: args["enabled"].boolValue ?? true)
        default:
            XCTFail("unknown method in vector")
            return .null
        }
    }
}
