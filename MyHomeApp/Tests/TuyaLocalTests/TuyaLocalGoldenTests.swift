import XCTest
@testable import TuyaLocal

/// Whole exchanges against tinytuya's frames: every byte the device sends must
/// equal tinytuya's, and every device reply tinytuya decoded must decode alike.
final class TuyaLocalGoldenTests: XCTestCase {
    private let versions: [TuyaLocalVersion] = [.v34, .v35]

    private func device(_ version: TuyaLocalVersion, connector: TuyaLocalConnector,
                        random: ScriptedRandom) -> TuyaLocalDevice {
        TuyaLocalDevice(id: Vectors.document["deviceId"].text, ip: "192.0.2.10", localKey: Vectors.key,
                        version: version, config: Vectors.config(),
                        environment: makeEnvironment(connector: connector, random: random))
    }

    /// Runs one scenario and returns what was sent plus the outcome.
    private func run(_ version: TuyaLocalVersion, scenario name: String)
        async -> (sent: [[UInt8]], status: [String: TuyaLocalValue]?, echo: [String: TuyaLocalValue]??, error: TuyaLocalError?) {
        let vector = Vectors.version(version)
        let scenario = vector["scenarios"][name]
        let replies = [vector["frames"]["deviceResp"].bytes] + scenario["deviceReplies"].items.map { $0.bytes }
        let connection = ScriptedConnection(incoming: replies)
        let random = ScriptedRandom(vector: vector)
        let subject = device(version, connector: ScriptedConnector(connections: [connection]), random: random)
        defer { XCTAssertEqual(random.remaining, 0, "\(version) \(name): unused random draws") }
        do {
            if scenario["command"].text == "control" {
                let dps = vector["setDps"].dictionary
                let echo = try await subject.set(dps: dps)
                return (connection.sent, nil, .some(echo), nil)
            }
            let status = try await subject.status()
            return (connection.sent, status, nil, nil)
        } catch let error as TuyaLocalError {
            return (connection.sent, nil, nil, error)
        } catch {
            XCTFail("unexpected error \(error)")
            return (connection.sent, nil, nil, nil)
        }
    }

    func testFramesSentMatchTinytuyaByteForByte() async {
        for version in versions {
            let vector = Vectors.version(version)
            for (name, command) in [("status_plain", "dpQuery"), ("set_ack_then_echo", "control")] {
                let result = await run(version, scenario: name)
                let frames = vector["frames"]
                XCTAssertEqual(result.sent.map(hexString),
                               [frames["start"].text, frames["finish"].text, frames[command].text],
                               "\(version) \(name)")
            }
        }
    }

    func testStatusReplies() async {
        for version in versions {
            for name in ["status_with_header", "status_plain", "status_after_empty_ack"] {
                let result = await run(version, scenario: name)
                let expected = Vectors.version(version)["scenarios"][name]["expectedDps"].dictionary
                XCTAssertNil(result.error, "\(version) \(name)")
                XCTAssertEqual(result.status, expected, "\(version) \(name)")
                XCTAssertEqual(result.status?["1"], .bool(true), "true must stay distinct from 1")
                XCTAssertEqual(result.status?["2"], .int(1000))
                XCTAssertEqual(result.status?["26"], .bool(false))
            }
        }
    }

    func testSetEchoAndAckOnly() async {
        for version in versions {
            let echoed = await run(version, scenario: "set_ack_then_echo")
            let expected = Vectors.version(version)["scenarios"]["set_ack_then_echo"]["expectedDps"].dictionary
            XCTAssertNil(echoed.error)
            XCTAssertEqual(echoed.echo, .some(.some(expected)), "\(version)")
            // tinytuya strips spaces inside string values; the echo shows the device saw that
            XCTAssertEqual(expected["3"], .string("twowords"))

            let acked = await run(version, scenario: "set_ack_only")
            XCTAssertNil(acked.error, "\(version)")
            XCTAssertEqual(acked.echo, .some(.none), "an ack without data reads as no echo")
        }
    }

    func testInvalidJSONReplyIsError900WithTinytuyaText() async {
        for version in versions {
            let result = await run(version, scenario: "status_invalid_json")
            XCTAssertEqual(result.error?.code, Vectors.version(version)["scenarios"]["status_invalid_json"]["expectedError"].intValue)
            XCTAssertEqual(result.error?.message, Vectors.errorTexts["900"])
            XCTAssertNotNil(result.error?.payload)
        }
    }

    func testRandomDrawOrderAndSequenceNumbers() async {
        for version in versions {
            let vector = Vectors.version(version)
            let draws = vector["randomDraws"].items.map { $0["hex"].bytes }
            let random = ScriptedRandom(draws: draws + draws)
            let first = ScriptedConnection(incoming: [vector["frames"]["deviceResp"].bytes,
                                                      vector["scenarios"]["status_plain"]["deviceReplies"].items[0].bytes])
            let second = ScriptedConnection(incoming: [])
            let subject = device(version, connector: ScriptedConnector(connections: [first, second]), random: random)
            _ = try? await subject.status()
            // 16-byte session nonce, then one 12-byte IV per frame on 3.5
            XCTAssertEqual(random.sizes, version == .v35 ? [16, 12, 12, 12] : [16], "\(version)")
            // a second exchange keeps counting: START carries sequence 4
            _ = try? await subject.status()
            let startHeader = second.sent.first.map { Array($0.prefix(version == .v35 ? 10 : 8)) } ?? []
            let seqno = TuyaLocalFraming.read32(startHeader, version == .v35 ? 6 : 4)
            XCTAssertEqual(seqno, 4, "\(version)")
        }
    }
}
