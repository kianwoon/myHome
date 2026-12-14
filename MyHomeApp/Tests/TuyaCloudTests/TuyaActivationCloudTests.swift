import Foundation
import XCTest
@testable import TuyaCloud

/// The activation calls: names and versions come from the config, the bodies have the documented
/// shape, values the device is later sent keep the cloud's types, and an error inside a successful
/// answer is an error. All ids and keys are fake.
final class TuyaActivationCloudTests: XCTestCase {
    private let api = TuyaActivationAPIConfig(
        tokenAction: "test.token", tokenVersion: "1.1", authKeyAction: "test.authkey", authKeyVersion: "3.1",
        activateAction: "test.activate", activateVersion: "1.2", metaAction: "test.meta", metaVersion: "1.3",
        metaKey: "channelKey", metaValue: "{\"enable\":1}", removeAction: "test.remove", removeVersion: "3.1",
        deviceAction: "test.device", deviceVersion: "4.2")

    private func client(_ replies: [TuyaJSON]) async throws -> (TuyaCloudClient, ScriptedTransport) {
        let transport = ScriptedTransport(responses: replies.map { ScriptedTransport.data(for: $0) })
        let client = try makeClient(transport: transport)
        await client.restoreSession(sid: "sid-fake")
        return (client, transport)
    }

    private func ok(_ result: TuyaJSON) -> TuyaJSON { ["success": true, "result": result] }

    private func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    private func postData(_ request: URLRequest) throws -> TuyaJSON {
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        let items = URLComponents(string: "?" + body)?.queryItems ?? []
        let text = try XCTUnwrap(items.first { $0.name == "postData" }?.value)
        return try TuyaJSON.parse(Data(text.utf8))
    }

    func testHomesListTheGroupIds() async throws {
        let (client, transport) = try await client([ok([["groupId": 4711, "name": "Flat"], ["name": "no id"]])])
        let homes = try await client.activationHomes()
        XCTAssertEqual(homes, [TuyaActivationHome(id: "4711", name: "Flat")])
        XCTAssertEqual(query(transport.requests[0])["a"], "tuya.m.location.list")
    }

    func testTokenCallUsesConfigNamesAndTheHomeAsGid() async throws {
        let (client, transport) = try await client([ok(["token": "tok-fake-01"])])
        let token = try await client.activationToken(homeId: "4711", timeZone: "+08:00", api: api)
        XCTAssertEqual(token, "tok-fake-01")
        let sent = query(transport.requests[0])
        XCTAssertEqual(sent["a"], "test.token")
        XCTAssertEqual(sent["v"], "1.1")
        XCTAssertEqual(sent["gid"], "4711")
        XCTAssertEqual(sent["sid"], "sid-fake")
        XCTAssertEqual(try postData(transport.requests[0])["timeZone"].text, "+08:00")
    }

    func testAuthKeyCallSendsUUIDAndEmptyMac() async throws {
        let (client, transport) = try await client([ok(["encryptedAuthKey": "aabb", "random": "ccdd"])])
        let pair = try await client.activationAuthKey(uuid: "fakeuuid01234567", api: api)
        XCTAssertEqual(pair.key, "aabb")
        XCTAssertEqual(pair.iv, "ccdd")
        let body = try postData(transport.requests[0])
        XCTAssertEqual(body["uuid"].text, "fakeuuid01234567")
        XCTAssertEqual(body["mac"], .string(""))
        XCTAssertEqual(query(transport.requests[0])["v"], "3.1")
    }

    func testAnErrorInsideAnAuthKeyAnswerIsAnErrorWithOnlyTheCode() async throws {
        let (client, _) = try await client([ok(["errorCode": "DEVICE_NOT_IN_FACTORY", "errorMsg": "secret detail"])])
        do {
            _ = try await client.activationAuthKey(uuid: "u", api: api)
            XCTFail("expected a throw")
        } catch let error as TuyaCloudError {
            XCTAssertEqual(error.code, "DEVICE_NOT_IN_FACTORY")
            XCTAssertFalse("\(error)".contains("secret detail"))
        }
    }

    private var releaseApi: TuyaActivationAPIConfig {
        var config = api
        config.resetKeyAction = "test.resetkey"
        config.resetKeyVersion = "1.4"
        config.bindStatusAction = "test.bindstatus"
        config.bindStatusVersion = "1.5"
        return config
    }

    func testResetKeyCallPostsUUIDMacAndEncryptedValueUnderTheConfiguredName() async throws {
        let (client, transport) = try await client([ok(["resetKey": "aabb", "random": "ccdd"])])
        let pair = try await client.activationResetKey(uuid: "fakeuuid01234567", mac: "", encryptedValue: "ABCD010F", api: releaseApi)
        XCTAssertEqual(pair.key, "aabb")
        XCTAssertEqual(pair.iv, "ccdd")
        let sent = query(transport.requests[0])
        XCTAssertEqual(sent["a"], "test.resetkey")
        XCTAssertEqual(sent["v"], "1.4")
        let body = try postData(transport.requests[0])
        XCTAssertEqual(body.objectValue?.keys, ["uuid", "mac", "encryptedValue"])
        XCTAssertEqual(body["uuid"].text, "fakeuuid01234567")
        XCTAssertEqual(body["mac"], .string(""))
        XCTAssertEqual(body["encryptedValue"].text, "ABCD010F", "the reset-key call says encryptedValue, not encryptValue")
    }

    func testResetKeyErrorInsideTheAnswerAndMissingFieldsAreErrors() async throws {
        let (client, _) = try await client([ok(["errorCode": "DEVICE_ALREADY_BIND", "resetKey": "aabb", "random": "ccdd"])])
        do {
            _ = try await client.activationResetKey(uuid: "u", mac: "", encryptedValue: "AA", api: releaseApi)
            XCTFail("expected a throw")
        } catch let error as TuyaCloudError {
            XCTAssertEqual(error.code, "DEVICE_ALREADY_BIND")
        }
        let (second, _) = try await self.client([ok(["random": "ccdd"])])
        do {
            _ = try await second.activationResetKey(uuid: "u", mac: "", encryptedValue: "AA", api: releaseApi)
            XCTFail("expected a throw")
        } catch {}
    }

    func testResetKeyWithoutItsConfigIsAConfigErrorBeforeAnyRequest() async throws {
        let (client, transport) = try await client([ok(["resetKey": "aabb", "random": "ccdd"])])
        do {
            _ = try await client.activationResetKey(uuid: "u", mac: "", encryptedValue: "AA", api: api)
            XCTFail("expected a throw")
        } catch let error as TuyaCloudError {
            XCTAssertEqual(error.code, "CONFIG_INVALID:resetKeyAction")
        }
        XCTAssertEqual(transport.requests.count, 0)
        XCTAssertNoThrow(try api.validate(), "the release names are optional for the rest of the activation")
    }

    func testBindStatusPostsEncryptValueAndReadsTheBoolean() async throws {
        let (client, transport) = try await client([ok(.bool(true))])
        let bound = try await client.activationBindStatus(uuid: "u", mac: "", encryptValue: "ABCD010F", api: releaseApi)
        XCTAssertEqual(bound, true)
        XCTAssertEqual(query(transport.requests[0])["a"], "test.bindstatus")
        XCTAssertEqual(query(transport.requests[0])["v"], "1.5")
        let body = try postData(transport.requests[0])
        XCTAssertEqual(body.objectValue?.keys, ["uuid", "mac", "encryptValue"])
        XCTAssertEqual(body["encryptValue"].text, "ABCD010F")
    }

    func testBindStatusIsSkippedWhenNotConfiguredAndAHalfConfigIsAnError() async throws {
        let (client, transport) = try await client([ok(.bool(true))])
        let skipped = try await client.activationBindStatus(uuid: "u", mac: "", encryptValue: "AA", api: api)
        XCTAssertNil(skipped)
        XCTAssertEqual(transport.requests.count, 0)
        var half = api
        half.bindStatusAction = "test.bindstatus"
        do {
            _ = try await client.activationBindStatus(uuid: "u", mac: "", encryptValue: "AA", api: half)
            XCTFail("expected a throw")
        } catch let error as TuyaCloudError {
            XCTAssertEqual(error.code, "CONFIG_INVALID:bindStatusVersion")
        }
    }

    func testActivateSendsTheFieldsInOrderAndKeepsTheAnswerTypes() async throws {
        let answer = ok(["devId": "vdev-fake-1", "localKey": "lk-fake-0123456789", "secKey": "sk-fake-0123456789",
                         "resultCode": "BLE_ACTIVE", "relyCloud": false, "capability": 5, "resetFactory": false,
                         "stdTimeZone": "+08:00", "dstIntervals": [], "schemaId": "s1", "unrelated": "x"])
        let (client, transport) = try await client([answer])
        let result = try await client.activationActivate(
            fields: [("uuid", "fakeuuid01234567"), ("devAttribute", 258), ("options", "{\"isFK\":true}")], api: api)
        XCTAssertEqual(result.devId, "vdev-fake-1")
        XCTAssertEqual(result.resultCode, "BLE_ACTIVE")
        XCTAssertFalse(result.relyCloud)
        XCTAssertNil(result.errorCode)
        XCTAssertEqual(result.fields["capability"], "5", "a number stays a number")
        XCTAssertEqual(result.fields["resetFactory"], "false")
        XCTAssertEqual(result.fields["dstIntervals"], "[]", "an array stays an array")
        XCTAssertEqual(result.fields["stdTimeZone"], "\"+08:00\"")
        XCTAssertNil(result.fields["unrelated"])
        XCTAssertNil(result.fields["timeZone"], "absent fields stay absent")
        XCTAssertFalse("\(result)\(result.debugDescription)".contains("lk-fake"))
        var dumped = ""
        dump(result, to: &dumped)
        XCTAssertFalse(dumped.contains("sk-fake"))

        let body = try postData(transport.requests[0])
        XCTAssertEqual(body.objectValue?.keys, ["uuid", "devAttribute", "options"])
        XCTAssertEqual(body["devAttribute"], .int(258))
        XCTAssertEqual(query(transport.requests[0])["a"], "test.activate")
        XCTAssertNil(query(transport.requests[0])["gid"], "the home is implied by the token")
    }

    func testActivateAnswerCarriesRelyCloudAndErrorCode() async throws {
        let (client, _) = try await client([ok(["devId": "d", "relyCloud": true, "errorCode": "GUEST_NOT_SUPPORT_STRONG_BIND"])])
        let result = try await client.activationActivate(fields: [("uuid", "u")], api: api)
        XCTAssertTrue(result.relyCloud)
        XCTAssertEqual(result.errorCode, "GUEST_NOT_SUPPORT_STRONG_BIND")
    }

    func testMetaIsAJSONStringWhoseValueIsItselfAJSONString() async throws {
        let (client, transport) = try await client([ok(true)])
        try await client.activationSaveMeta(devId: "vdev-fake-1", api: api)
        let body = try postData(transport.requests[0])
        XCTAssertEqual(body["devId"].text, "vdev-fake-1")
        let metas = try TuyaJSON.parse(Data(body["metas"].text.utf8))
        XCTAssertEqual(metas["channelKey"], .string("{\"enable\":1}"))
        XCTAssertEqual(query(transport.requests[0])["a"], "test.meta")
    }

    func testRemoveIsAResetWithoutFactoryReset() async throws {
        let (client, transport) = try await client([ok(true)])
        try await client.activationRemove(devId: "vdev-fake-1", api: api)
        let body = try postData(transport.requests[0])
        XCTAssertEqual(body["devId"].text, "vdev-fake-1")
        XCTAssertEqual(body["resetFactory"], .bool(false))
        XCTAssertEqual(query(transport.requests[0])["v"], "3.1")
        let (failing, _) = try await self.client([ok(false)])
        do { try await failing.activationRemove(devId: "d", api: api); XCTFail("expected a throw") } catch {}
    }

    func testRemoveWithWipeSendsResetFactoryTrueOnTheSameCall() async throws {
        let (client, transport) = try await client([ok(true)])
        try await client.activationRemove(devId: "vdev-fake-1", api: api, resetFactory: true)
        let body = try postData(transport.requests[0])
        XCTAssertEqual(body["devId"].text, "vdev-fake-1")
        XCTAssertEqual(body["resetFactory"], .bool(true))
        XCTAssertEqual(query(transport.requests[0])["a"], "test.remove")
        XCTAssertEqual(query(transport.requests[0])["v"], "3.1")
    }

    func testDeviceKeysReadTheRecord() async throws {
        let (client, transport) = try await client([ok(["localKey": "lk-fake-0123456789", "secKey": "sk-fake-0123456789"]),
                                                    ok(["localKey": "lk-fake-0123456789"]), ok(["name": "no key"])])
        let both = try await client.activationDeviceKeys(devId: "d", api: api)
        XCTAssertEqual(both.localKey, "lk-fake-0123456789")
        XCTAssertEqual(both.secKey, "sk-fake-0123456789")
        XCTAssertEqual(query(transport.requests[0])["v"], "4.2")
        let noSec = try await client.activationDeviceKeys(devId: "d", api: api)
        XCTAssertNil(noSec.secKey)
        do { _ = try await client.activationDeviceKeys(devId: "d", api: api); XCTFail("expected a throw") } catch {}
    }

    func testConfigValidationNamesTheEmptyKeyAndDecodesFromAPlist() throws {
        try api.validate()
        var broken = api
        broken.removeVersion = " "
        XCTAssertThrowsError(try broken.validate()) { XCTAssertEqual(($0 as? TuyaCloudError)?.code, "CONFIG_INVALID:removeVersion") }
        let plist = try PropertyListEncoder().encode(api)
        XCTAssertEqual(try PropertyListDecoder().decode(TuyaActivationAPIConfig.self, from: plist), api)
        XCTAssertThrowsError(try PropertyListDecoder().decode(TuyaActivationAPIConfig.self, from: try PropertyListEncoder().encode(["tokenAction": "x"])))
    }

    /// A typo in the shipped example would fail the whole app config: its `api` dictionary must decode and validate.
    func testTheExamplePlistApiDictionaryDecodesAndValidates() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Config/TuyaCloud.example.plist")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        let section = try XCTUnwrap(plist?["tuyaBLEActivation"] as? [String: Any])
        let data = try PropertyListSerialization.data(fromPropertyList: try XCTUnwrap(section["api"]), format: .xml, options: 0)
        let decoded = try PropertyListDecoder().decode(TuyaActivationAPIConfig.self, from: data)
        try decoded.validate()
        XCTAssertEqual(decoded.removeAction, "thing.m.device.reset")
        XCTAssertEqual(decoded.deviceVersion, "4.1")
        XCTAssertEqual(try decoded.resetKeyCall().action, "m.thing.device.reset.key.get")
        XCTAssertEqual(try decoded.resetKeyCall().version, "1.0")
        XCTAssertEqual(try XCTUnwrap(decoded.bindStatusCall()).action, "thing.m.device.bind.status.get")
        XCTAssertEqual(try XCTUnwrap(decoded.bindStatusCall()).version, "1.1")
    }

    func testAnEmptyConfigBlocksTheCallBeforeAnyRequest() async throws {
        let (client, transport) = try await client([ok(["token": "t"])])
        var broken = api
        broken.tokenAction = ""
        do { _ = try await client.activationToken(homeId: "1", timeZone: "z", api: broken); XCTFail("expected a throw") } catch {}
        XCTAssertEqual(transport.requests.count, 0)
    }
}
