import XCTest
@testable import TuyaLocal

/// tinytuya's error mapping: key length and negotiation failures are 914,
/// connect timeouts 905, other connect failures 901.
final class TuyaLocalErrorTests: XCTestCase {
    private func device(key: String = Vectors.key, version: TuyaLocalVersion = .v35,
                        connector: TuyaLocalConnector, draws: [[UInt8]] = []) -> TuyaLocalDevice {
        TuyaLocalDevice(id: "bf0123456789abcdef0123", ip: "192.0.2.10", localKey: key, version: version,
                        config: Vectors.config(),
                        environment: makeEnvironment(connector: connector, random: ScriptedRandom(draws: draws)))
    }

    private func expect(_ code: Int, text: String, _ body: () async throws -> Void,
                        file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("expected error \(code)", file: file, line: line)
        } catch let error as TuyaLocalError {
            XCTAssertEqual(error.code, code, file: file, line: line)
            XCTAssertEqual(error.message, text, file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }

    func testErrorTextsComeFromTinytuyaVectors() {
        let texts = Vectors.errorTexts
        XCTAssertEqual(texts["901"], "Network Error: Unable to Connect")
        XCTAssertEqual(texts["905"], "Network Error: Device Unreachable")
        XCTAssertEqual(texts["914"], "Check device key or version")
        XCTAssertEqual(TuyaLocalError(code: 914, message: texts["914"]).description, "914 Check device key or version")
    }

    func testShortKeyIs914WithoutConnecting() async {
        for key in ["", "short", "0123456789abcdefg"] {
            let connector = ScriptedConnector()
            let subject = device(key: key, connector: connector)
            await expect(914, text: Vectors.errorTexts["914"] ?? "") { _ = try await subject.status() }
            XCTAssertEqual(connector.connectCount, 0, "no connection for a bad key")
        }
    }

    func testConnectTimeoutIs905AndRefusalIs901() async {
        let timedOut = device(connector: ScriptedConnector(failure: .connectTimedOut))
        await expect(905, text: Vectors.errorTexts["905"] ?? "") { _ = try await timedOut.status() }
        let refused = device(connector: ScriptedConnector(failure: .connectFailed))
        await expect(901, text: Vectors.errorTexts["901"] ?? "") { _ = try await refused.status() }
        let setFailed = device(connector: ScriptedConnector(failure: .connectFailed))
        await expect(901, text: Vectors.errorTexts["901"] ?? "") { _ = try await setFailed.set(dps: ["1": true]) }
    }

    /// Real Network.framework path: a closed loopback port parks NWConnection
    /// in .waiting (ECONNREFUSED); the connector must turn that into 901 at once.
    func testRefusedLoopbackPortThroughNetworkFrameworkIs901() async {
        let subject = TuyaLocalDevice(id: "bf0123456789abcdef0123", ip: "127.0.0.1", localKey: Vectors.key,
                                      version: .v35, config: Vectors.config(port: 1))
        await expect(901, text: Vectors.errorTexts["901"] ?? "") { _ = try await subject.status() }
    }

    func testSilentDeviceDuringNegotiationIs914() async {
        for version in [TuyaLocalVersion.v34, .v35] {
            let vector = Vectors.version(version)
            let connection = ScriptedConnection(incoming: [])
            let draws = vector["randomDraws"].items.map { $0["hex"].bytes }
            let subject = device(version: version, connector: ScriptedConnector(connections: [connection]), draws: draws)
            await expect(914, text: Vectors.errorTexts["914"] ?? "") { _ = try await subject.status() }
            XCTAssertEqual(connection.sent.count, 1, "only START was sent")
            XCTAssertTrue(connection.closed)
        }
    }

    func testWrongKeyOrBadNonceHMACIs914() async {
        for version in [TuyaLocalVersion.v34, .v35] {
            let vector = Vectors.version(version)
            let draws = vector["randomDraws"].items.map { $0["hex"].bytes }
            // the device answers with a RESP built for another key: a different local key
            let connection = ScriptedConnection(incoming: [vector["frames"]["deviceResp"].bytes])
            let subject = device(key: "fedcba9876543210", version: version,
                                 connector: ScriptedConnector(connections: [connection]), draws: draws)
            await expect(914, text: Vectors.errorTexts["914"] ?? "") { _ = try await subject.status() }
        }
    }

    func testNoReplyAfterNegotiationIs902() async {
        for version in [TuyaLocalVersion.v34, .v35] {
            let vector = Vectors.version(version)
            let draws = vector["randomDraws"].items.map { $0["hex"].bytes }
            let connection = ScriptedConnection(incoming: [vector["frames"]["deviceResp"].bytes])
            let subject = device(version: version, connector: ScriptedConnector(connections: [connection]), draws: draws)
            await expect(902, text: Vectors.errorTexts["902"] ?? "") { _ = try await subject.status() }
            XCTAssertEqual(connection.sent.count, 3, "START, FINISH, DP_QUERY")
        }
    }

    func testVersionParsing() {
        XCTAssertEqual(TuyaLocalVersion(3.5), .v35)
        XCTAssertEqual(TuyaLocalVersion(string: "v3.4"), .v34)
        XCTAssertEqual(TuyaLocalVersion(string: " 3.5 "), .v35)
        XCTAssertNil(TuyaLocalVersion(3.3))
        XCTAssertNil(TuyaLocalVersion(string: "3.1"))
    }

    func testDpOrderIsNumeric() {
        XCTAssertEqual(["21", "3", "1", "2", "x"].sorted(by: TuyaLocalDevice.dpOrder), ["1", "2", "3", "21", "x"])
    }
}
