import Foundation
import XCTest
@testable import TuyaOpenAPI

/// Response parsing with canned JSON, plus the pieces that need no vectors.
final class TuyaOpenAPIParsingTests: XCTestCase {
    private func client(_ replies: [String], deviceID: String? = nil, token: String? = "tok") throws
        -> (TuyaOpenAPIClient, ScriptedTransport) {
        let transport = ScriptedTransport(responses: replies.map { Data($0.utf8) })
        return (try makeClient(transport: transport, deviceID: deviceID, token: token), transport)
    }

    // MARK: JSON

    func testParserKeepsKeyOrderAndNumberKinds() throws {
        let value = try OAJSON.parse(Data(#"{"b": 1, "a": 2.0, "c": [true, null, "xé😀"], "d": 1e3}"#.utf8))
        XCTAssertEqual(value.objectValue?.keys, ["b", "a", "c", "d"])
        XCTAssertEqual(value["b"], .int(1))
        XCTAssertEqual(value["a"], .double(2.0))
        XCTAssertEqual(value["d"], .double(1000))
        XCTAssertEqual(value["c"]?.arrayValue?.last?.stringValue, "x\u{e9}\u{1F600}")
    }

    func testParserRejectsGarbage() {
        for text in ["", "{", #"{"a" 1}"#, "[1,]x", "nul", #""\q""#, "{} extra"] {
            XCTAssertThrowsError(try OAJSON.parse(Data(text.utf8)), text)
        }
    }

    func testPythonDumpsMatchesJsonDumpsDefaults() {
        let value: OAJSON = ["a": [1, 2.5, nil, true], "k\u{e9}": "line\n\"q\"\\ \u{7f} \u{1F600}"]
        let slash = "\\"
        let expected = "{\"a\": [1, 2.5, null, true], \"k" + slash + "u00e9\": \"line" + slash + "n" + slash + "\"q" + slash + "\""
            + slash + slash + " " + slash + "u007f " + slash + "ud83d" + slash + "ude00\"}"
        XCTAssertEqual(value.pythonDumps(), expected)
        XCTAssertEqual(OAJSON.double(1e16).pythonDumps(), "1e+16")
        XCTAssertEqual(OAJSON.double(1e-5).pythonDumps(), "1e-05")
    }

    func testPythonRepr() {
        XCTAssertEqual(OAJSON.pythonRepr(string: "plain"), "'plain'")
        XCTAssertEqual(OAJSON.pythonRepr(string: "it's"), "\"it's\"")
        XCTAssertEqual(OAJSON.pythonRepr(string: "a'b\"c"), #"'a\'b"c'"#)
        XCTAssertEqual(OAJSON.pythonRepr(string: "t\tn\n\u{1}"), #"'t\tn\n\x01'"#)
        XCTAssertEqual(OAJSON.pythonRepr(bytes: Data("<h>\u{e9}\n".utf8)), #"b'<h>\xc3\xa9\n'"#)
        XCTAssertEqual(OAJSON.pythonRepr(nil), "None")
    }

    // MARK: Errors

    func testErrorDictAndBridgeText() async throws {
        let (api, _) = try client([#"{"success": false, "code": 1106, "msg": "permission deny", "t": 1}"#])
        do {
            _ = try await api.getstatus("dev")
            XCTFail("expected failure")
        } catch let error as TuyaOpenAPIError {
            XCTAssertEqual(error.number, TuyaOpenAPIErrorNumber.cloud)
            XCTAssertEqual(error.serverCode, "1106")
            XCTAssertEqual(error.serverMessage, "permission deny")
            XCTAssertEqual(error.text, "Error Response from Tuya Cloud: 913: Error from Tuya Cloud: 'permission deny'")
            XCTAssertEqual(error.errorDict["Err"], "913")
            XCTAssertEqual(error.errorDict["Error"], "Error Response from Tuya Cloud")
        }
    }

    func testMissingParametersMirrorTinytuya() async throws {
        let (api, transport) = try client([])
        for call in [{ _ = try await api.getstatus("") }, { _ = try await api.getconnectstatus("") },
                     { _ = try await api.sendcommand("dev", commands: .object(OAObject())) },
                     { _ = try await api.sendcommand("", commands: ["commands": [1]]) }] as [() async throws -> Void] {
            do {
                try await call()
                XCTFail("expected error")
            } catch let error as TuyaOpenAPIError {
                XCTAssertEqual(error.number, TuyaOpenAPIErrorNumber.params)
            }
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testRawFailureBodyKeepsServerCodeAndMessage() async throws {
        let (api, _) = try client([#"{"code": 28841004, "msg": "quota", "success": false}"#])
        do {
            _ = try await api.getdevices()
            XCTFail("expected failure")
        } catch let error as TuyaOpenAPIError {
            XCTAssertEqual(error.kind, .rawBody)
            XCTAssertEqual(error.serverCode, "28841004")
            XCTAssertEqual(error.serverMessage, "quota")
            XCTAssertEqual(error.text, "")
        }
    }

    func testTransportFailureCarriesOnlyTheClassName() async throws {
        let (api, transport) = try client([])
        transport.failWith = URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://x/?sign=SECRET"])
        do {
            _ = try await api.getstatus("dev")
            XCTFail("expected failure")
        } catch let error as TuyaOpenAPIError {
            XCTAssertEqual(error.kind, .transport)
            XCTAssertFalse(error.description.contains("SECRET"))
            XCTAssertFalse("\(error.errorDict)".contains("SECRET"))
        }
    }

    func testTokenFailureStaysOnTheClientAndBlocksCalls() async throws {
        let (api, transport) = try client([#"{"success": false, "msg": "sign invalid", "code": 1004}"#], token: nil)
        do {
            _ = try await api.getstatus("dev")
            XCTFail("expected failure")
        } catch let error as TuyaOpenAPIError {
            XCTAssertEqual(error.number, TuyaOpenAPIErrorNumber.cloudToken)
            XCTAssertEqual(error.serverMessage, "sign invalid")
            XCTAssertEqual(error.payload, "Cloud _gettoken() failed: 'sign invalid'")
        }
        let hasToken = await api.hasToken
        XCTAssertFalse(hasToken)
        XCTAssertEqual(transport.requests.count, 1)
    }

    // MARK: Canned replies

    func testGetstatusAndCommandReturnWholeBody() async throws {
        let (api, _) = try client([#"{"result": [{"code": "switch_1", "value": true}], "success": true, "t": 5}"#,
                                   #"{"result": true, "success": true, "t": 6}"#])
        let status = try await api.getstatus("dev")
        XCTAssertEqual(status.result?.arrayValue?.first?["code"], "switch_1")
        let sent = try await api.sendCommands("dev", [("switch_1", false)])
        XCTAssertEqual(sent.result, true)
    }

    func testRenameSucceededNeedsSuccessAndResult() async throws {
        let (api, transport) = try client([#"{"result": true, "success": true}"#, #"{"result": false, "success": true}"#,
                                           #"{"success": false, "msg": "no"}"#])
        let good = try await api.renameDevice("dev", name: "Lamp")
        let falsy = try await api.renameDevice("dev", name: "Lamp")
        let failed = try await api.renameDevice("dev", name: "Lamp")
        XCTAssertTrue(api.renameSucceeded(good))
        XCTAssertFalse(api.renameSucceeded(falsy))
        XCTAssertFalse(api.renameSucceeded(failed))
        XCTAssertEqual(transport.requests.first?.httpMethod, "PUT")
        XCTAssertEqual(transport.requests.first.flatMap { $0.httpBody }.map { String(decoding: $0, as: UTF8.self) }, #"{"name": "Lamp"}"#)
    }

    func testTimerFailureThrowsReplyWithServerMessage() async throws {
        let (api, _) = try client([#"{"success": false, "code": 2001, "msg": "group not found"}"#])
        do {
            _ = try await api.deleteTimerGroup("dev", category: "c", group: "g")
            XCTFail("expected failure")
        } catch let error as TuyaOpenAPIError {
            XCTAssertEqual(error.kind, .rawBody)
            XCTAssertEqual(error.serverMessage, "group not found")
            XCTAssertEqual(error.body?["code"], 2001)
        }
    }

    func testSpecParsingNormalisesLikeBridge() throws {
        let reply = try OAJSON.parse(Data(#"""
        {"result": {"functions": [{"code": "bright", "dp_id": 22, "type": "Integer", "values": "{\"min\": 10, \"max\": 1000}"},
                                  {"code": "mode", "dp_id": "21", "type": "Enum", "values": "not json"}, {"code": "nodp"}, 7],
                    "status": [{"code": "bright", "dp_id": 22}, {"code": "battery", "dp_id": 4}, {"code": "", "dp_id": 9}]},
         "success": true}
        """#.utf8))
        let parsed = try XCTUnwrap(TuyaOpenAPISpec.parse(reply))
        XCTAssertEqual(parsed.spec.keys, ["22", "21"])
        XCTAssertEqual(parsed.spec["22"]?["values"]?["max"], 1000)
        XCTAssertEqual(parsed.spec["21"]?["values"], "not json")
        XCTAssertEqual(parsed.codes.keys, ["bright", "battery"])
        XCTAssertEqual(parsed.codes["battery"], "4")
        XCTAssertNil(TuyaOpenAPISpec.parse(["success": false, "msg": "x"]))
    }

    func testConnectStatusRejectsNonBoolean() async throws {
        let (api, _) = try client([#"{"result": {"online": "yes"}, "success": true}"#])
        do {
            _ = try await api.getconnectstatus("dev")
            XCTFail("expected failure")
        } catch let error as TuyaOpenAPIError {
            XCTAssertEqual(error.kind, .malformed)
        }
    }

    // MARK: Config, secrets

    func testClientRejectsMissingKeyOrSecretAndBadConfig() {
        let transport = ScriptedTransport(responses: [])
        XCTAssertThrowsError(try TuyaOpenAPIClient(
            config: Vectors.config, credentials: TuyaOpenAPICredentials(apiRegion: "us", apiKey: "", apiSecret: "s"),
            transport: transport)) { error in
            XCTAssertEqual((error as? TuyaOpenAPIError)?.number, TuyaOpenAPIErrorNumber.cloudKey)
            XCTAssertEqual((error as? TuyaOpenAPIError)?.text, "Missing Tuya Cloud Key and Secret: 909: Tuya Cloud Key and Secret required")
        }
        var config = Vectors.config
        config.requestTimeoutSeconds = 0
        XCTAssertThrowsError(try makeClient(transport: transport, config: config))
        config = Vectors.config
        config.defaultHost = ""
        XCTAssertThrowsError(try makeClient(transport: transport, config: config))
    }

    func testSecretsNeverAppearInDescriptions() async throws {
        let credentials = TuyaOpenAPICredentials(apiRegion: "eu", apiKey: Vectors.apiKey, apiSecret: Vectors.apiSecret)
        for text in ["\(credentials)", String(reflecting: credentials), credentials.description] {
            XCTAssertFalse(text.contains(Vectors.apiSecret))
            XCTAssertFalse(text.contains(Vectors.apiKey))
        }
        let (api, _) = try client([#"{"success": false, "msg": "bad"}"#])
        do {
            _ = try await api.getstatus("dev")
        } catch {
            XCTAssertFalse("\(error)".contains("tok"))
            XCTAssertFalse("\(error)".contains(Vectors.apiSecret))
        }
        let rendered = "\(api)"
        XCTAssertFalse(rendered.contains(Vectors.apiSecret))
    }

    func testRegionFallsBackToDefaultHost() {
        XCTAssertEqual(Vectors.config.host(forRegion: "ZZ"), Vectors.config.defaultHost)
        XCTAssertNotEqual(Vectors.config.host(forRegion: "EU"), Vectors.config.defaultHost)
    }

    func testRosterByDeviceIDSkipsEmptyAndJoinsUsers() async throws {
        let (api, transport) = try client([
            #"{"result": {"uid": "u1"}, "success": true}"#,
            #"{"result": [{"id": "d1", "name": "  Lamp ", "local_key": "k", "icon": "i.png", "uid": "u1"}], "success": true}"#,
            #"{"result": [{"id": "d1", "mac": "m", "uuid": "uu", "sn": "s"}], "success": true}"#
        ], deviceID: " , devA ,")
        let devices = try await api.getdevices()
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices[0]["name"], "Lamp")
        XCTAssertEqual(devices[0]["key"], "k")
        XCTAssertEqual(devices[0]["mac"], "m")
        XCTAssertEqual(devices[0]["uuid"], "uu")
        XCTAssertEqual(devices[0]["icon"], .string("https://images." + String(Vectors.config.host(forRegion: "us").dropFirst("openapi.".count)) + "/i.png"))
        XCTAssertEqual(transport.requests.count, 3)
    }
}
