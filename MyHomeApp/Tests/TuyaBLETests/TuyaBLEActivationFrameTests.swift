import XCTest
@testable import TuyaBLE

/// Pure layers of the BLE activation: flag 11/12 frames, DEVICE_INFO and code-26 parsing, the PAIR
/// layouts, the code-27 chunker and its JSON.
final class TuyaBLEActivationFrameTests: XCTestCase {
    private typealias F = ActivationFixture

    // MARK: Flags 11 / 12

    func testFlag11AndFlag12FramesRoundTripAndUseTheRightKeys() throws {
        var client = try TuyaBLEKeys(activationKey: F.key11, fixedIV: F.iv)
        var device = try TuyaBLEKeys(activationKey: F.key11, fixedIV: F.iv)
        let info = TuyaBLEMessage(seq: 1, responseTo: 0, code: .deviceInfo, payload: [0x00, 0xF3])
        let sealedInfo = try TuyaBLEMessageCodec.seal(info, keys: client, iv: [UInt8](repeating: 5, count: 16))
        XCTAssertEqual(sealedInfo[0], 11)
        XCTAssertEqual(Array(sealedInfo[1..<17]), F.iv, "DEVICE_INFO is sealed with the cloud's IV, still sent in the frame")
        XCTAssertEqual(try TuyaBLEMessageCodec.open(sealedInfo, keys: device), info)

        client.deriveActivationSession(srand: F.srand)
        device.deriveActivationSession(srand: F.srand)
        let pair = TuyaBLEMessage(seq: 2, responseTo: 0, code: .pair, payload: [1, 2, 3])
        let sealedPair = try TuyaBLEMessageCodec.seal(pair, keys: client, iv: [UInt8](repeating: 5, count: 16))
        XCTAssertEqual(sealedPair[0], 12)
        XCTAssertEqual(Array(sealedPair[1..<17]), [UInt8](repeating: 5, count: 16), "later frames use a fresh IV")
        XCTAssertEqual(try TuyaBLEMessageCodec.open(sealedPair, keys: device), pair)
        // The session key is md5(login key + srand): a device that derived it from other bytes cannot open it.
        var wrong = try TuyaBLEKeys(activationKey: F.key11, fixedIV: F.iv)
        wrong.deriveActivationSession(srand: [1, 2, 3, 4, 5, 6])
        XCTAssertThrowsError(try TuyaBLEMessageCodec.open(sealedPair, keys: wrong))
    }

    func testActivationKeysNeedOneBlockEach() {
        XCTAssertThrowsError(try TuyaBLEKeys(activationKey: [1, 2, 3], fixedIV: F.iv))
        XCTAssertThrowsError(try TuyaBLEKeys(activationKey: F.key11, fixedIV: [1]))
    }

    func testSecurityFlagsOfEveryScheduleAreDistinct() {
        XCTAssertEqual([TuyaBLESecurity.classic, .v2, .activation].map(\.loginFlag), [4, 14, 11])
        XCTAssertEqual([TuyaBLESecurity.classic, .v2, .activation].map(\.sessionFlag), [5, 15, 12])
    }

    // MARK: DEVICE_INFO

    func testDeviceInfoOffsetsAndFlagBits() throws {
        let info = try TuyaBLEActivationInfo(payload: F.infoPayload(flagByte: 0x32, isBind: 1, flag2: 0x06, oldDevID: "olddev001"))
        XCTAssertEqual(info.deviceVersion, "1.2")
        XCTAssertEqual(info.protocolText, "4.8")
        XCTAssertEqual(info.protocolVersionNumber, 48)
        XCTAssertEqual(info.srand, F.srand)
        XCTAssertEqual(info.authKey, F.authKey)
        XCTAssertTrue(info.needsDeviceAuth, "bit 1")
        XCTAssertTrue(info.needsBeaconKey, "bit 4")
        XCTAssertTrue(info.plugPlay, "bit 5")
        XCTAssertTrue(info.isBind)
        XCTAssertEqual(info.flag2, 0x06)
        XCTAssertEqual(info.oldDevID, "olddev001")
        XCTAssertEqual(info.capability, [1, 2, 3])
        XCTAssertEqual(info.payloadLength, 90)
        let clear = try TuyaBLEActivationInfo(payload: F.infoPayload())
        XCTAssertFalse(clear.needsDeviceAuth)
        XCTAssertFalse(clear.hasOldDevID)
        XCTAssertNil(clear.refusal)
    }

    func testShortDeviceInfoStillParsesWithAbsentOptionalFields() throws {
        let info = try TuyaBLEActivationInfo(payload: Array(F.infoPayload().prefix(46)))
        XCTAssertNil(info.flag2)
        XCTAssertNil(info.capability)
        XCTAssertEqual(info.oldDevID, "")
        XCTAssertThrowsError(try TuyaBLEActivationInfo(payload: Array(F.infoPayload().prefix(45))))
    }

    func testRefusals() throws {
        XCTAssertEqual(try TuyaBLEActivationInfo(payload: F.infoPayload(flagByte: 0x02)).refusal, .needsDeviceAuth)
        XCTAssertEqual(try TuyaBLEActivationInfo(payload: F.infoPayload(isBind: 1, oldDevID: "other")).refusal, .boundElsewhere)
        XCTAssertNil(try TuyaBLEActivationInfo(payload: F.infoPayload(isBind: 1)).refusal, "bound but no earlier id is not foreign")
        XCTAssertNil(try TuyaBLEActivationInfo(payload: F.infoPayload(oldDevID: "left-over")).refusal, "an id without isBind is not bound")
    }

    func testCloudAuthKeyIsTheFirstHalfOfLowercaseHexFromProtocol33() throws {
        let info = try TuyaBLEActivationInfo(payload: F.infoPayload())
        XCTAssertEqual(info.cloudEncryptedAuthKey, String(TuyaBLEActivationFrames.hex(F.authKey).prefix(32)))
        var old = F.infoPayload()
        old[2] = 3; old[3] = 2
        let legacy = try TuyaBLEActivationInfo(payload: old).cloudEncryptedAuthKey
        XCTAssertEqual(Data(base64Encoded: legacy), Data(TuyaBLECrypto.md5(F.authKey)))
    }

    func testInfoNeverPrintsItsSecrets() throws {
        let info = try TuyaBLEActivationInfo(payload: F.infoPayload())
        for text in ["\(info)", "\(info.debugDescription)", String(reflecting: info)] {
            XCTAssertFalse(text.contains(TuyaBLEActivationFrames.hex(F.srand)))
            XCTAssertFalse(text.contains(TuyaBLEActivationFrames.hex(F.authKey)))
        }
        var dumped = ""
        dump(info, to: &dumped)
        XCTAssertFalse(dumped.contains("srand"))
        XCTAssertFalse(dumped.contains("authKey"))
    }

    // MARK: PAIR layouts

    func testPairLayoutsAreEightyTwoAndEightyFiveBytes() throws {
        let sdk = try TuyaBLEActivationFrames.pairPayload(uuid: F.uuid, layout: .init(marker: 1, trailer: []))
        XCTAssertEqual(sdk.count, 82)
        XCTAssertEqual(Array(sdk[0..<16]), Array(F.uuid.utf8))
        XCTAssertEqual(Array(sdk[16..<44]), [UInt8](repeating: 0, count: 28), "login key and dev id are zero")
        XCTAssertEqual(Array(sdk[44..<46]), [0x00, 0x01], "beacon byte, then the SDK marker")
        XCTAssertEqual(Array(sdk[46...]), [UInt8](repeating: 0, count: 36), "both keys and the verify bytes are zero")

        let capture = try TuyaBLEActivationFrames.pairPayload(uuid: F.uuid, layout: .init(marker: 5, trailer: [0x02, 0x00, 0x01]))
        XCTAssertEqual(capture.count, 85)
        XCTAssertEqual(Array(capture[44..<46]), [0x00, 0x05])
        XCTAssertEqual(Array(capture[82...]), [0x02, 0x00, 0x01])
    }

    func testUUIDIsPaddedOrHexDecodedAndNeverTruncated() throws {
        XCTAssertEqual(try TuyaBLEActivationFrames.uuid16("abc"), Array("abc".utf8) + [UInt8](repeating: 0xFF, count: 13))
        let hexUUID = "0102030405060708090a"
        XCTAssertEqual(try TuyaBLEActivationFrames.uuid16(hexUUID), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10] + [UInt8](repeating: 0xFF, count: 6))
        XCTAssertThrowsError(try TuyaBLEActivationFrames.uuid16("this-uuid-is-longer-than-sixteen"))
        XCTAssertThrowsError(try TuyaBLEActivationFrames.uuid16(""))
    }

    // MARK: Code 26

    func testWifiInfoOffsets() throws {
        let info = try TuyaBLEWifiDevInfo(payload: F.wifiPayload(needSchema: true, packetMaxSize: 0x0123, devID: "dev-from-device"))
        XCTAssertEqual(info.protocolVersion, "3.3")
        XCTAssertEqual(info.devAttribute, 0x0102)
        XCTAssertEqual(info.baselineVersion, "1.4")
        XCTAssertEqual(info.softVersion, "1.2.3")
        XCTAssertEqual(info.cadVersion, "4.5.6")
        XCTAssertEqual(info.cdVersion, "7.8.9")
        XCTAssertEqual(info.moduleSoftVersion, "1.0.7")
        XCTAssertEqual(info.moduleOTAChannel, 2)
        XCTAssertTrue(info.moduleOnline)
        XCTAssertTrue(info.isFK)
        XCTAssertEqual(info.optionsOTAChannel, 3)
        XCTAssertTrue(info.needSchema)
        XCTAssertEqual(info.packetMaxSize, 0x0123)
        XCTAssertEqual(info.productKey, F.productKey)
        XCTAssertEqual(info.firmwareKey, "fakefirmwarekey1")
        XCTAssertEqual(info.devID, "dev-from-device", "NUL padding is trimmed")
        XCTAssertEqual(info.uuid, F.uuid)
        XCTAssertEqual(info.udf, "udf")
        XCTAssertFalse(try TuyaBLEWifiDevInfo(payload: F.wifiPayload(needSchema: false)).needSchema)
        XCTAssertEqual(try TuyaBLEWifiDevInfo(payload: F.wifiPayload()).devID, "")
    }

    func testWifiInfoRejectsATruncatedReplyAndToleratesNoUdf() throws {
        let full = F.wifiPayload()
        XCTAssertThrowsError(try TuyaBLEWifiDevInfo(payload: Array(full.prefix(88))))
        XCTAssertThrowsError(try TuyaBLEWifiDevInfo(payload: Array(full.prefix(89 + 3))), "uuid cut short")
        let noUDF = try TuyaBLEWifiDevInfo(payload: Array(full.prefix(89 + F.uuid.utf8.count)))
        XCTAssertEqual(noUDF.udf, "")
    }

    // MARK: Code 27

    private let sampleJSON = Array(String(repeating: "0123456789", count: 13).utf8) // 130 bytes

    func testChunkerSplitsBySizeWithVarintHeaders() throws {
        let chunks = TuyaBLEActivationChunker.chunks(json: sampleJSON, packetMaxSize: 60, floor: 20)
        // First header: varint(0) = 00, varint(130) = 82 01, version 20: four bytes.
        XCTAssertEqual(Array(chunks[0].prefix(4)), [0x00, 0x82, 0x01, 0x20])
        XCTAssertEqual(chunks[0].count, 60)
        XCTAssertEqual(chunks[1][0], 0x01)
        XCTAssertEqual(chunks[1].count, 60, "later chunks carry a one-byte header")
        XCTAssertEqual(chunks[2][0], 0x02)
        var rebuilt = Array(chunks[0].dropFirst(4))
        for chunk in chunks.dropFirst() { rebuilt += chunk.dropFirst() }
        XCTAssertEqual(rebuilt, sampleJSON)
        XCTAssertEqual(chunks.count, 3)
    }

    func testChunkerSinglePacketAndFloor() {
        let small = Array("{\"a\":1}".utf8)
        let single = TuyaBLEActivationChunker.chunks(json: small, packetMaxSize: 200, floor: 20)
        XCTAssertEqual(single, [[0x00, 0x07, 0x20] + small])
        // A reported size under the floor is raised to it.
        let floored = TuyaBLEActivationChunker.chunks(json: sampleJSON, packetMaxSize: 5, floor: 20)
        XCTAssertEqual(floored[0].count, 20)
        XCTAssertEqual(floored[1].count, 20)
    }

    func testChunkReplyStatuses() {
        XCTAssertEqual(TuyaBLEChunkReply(payload: [0]), .done)
        XCTAssertEqual(TuyaBLEChunkReply(payload: [1]), .next)
        XCTAssertEqual(TuyaBLEChunkReply(payload: [2]), .rejected(2))
        XCTAssertEqual(TuyaBLEChunkReply(payload: [3]), .rejected(3))
        XCTAssertEqual(TuyaBLEChunkReply(payload: [9]), .malformed)
        XCTAssertEqual(TuyaBLEChunkReply(payload: []), .malformed)
    }

    func testActivateInfoJSONKeepsCloudTypesAndLeavesPacketMaxSizeOut() throws {
        let result = F.activateResult()
        let withSchema = String(decoding: TuyaBLEActivationJSON.activateInfo(result, needSchema: true), as: UTF8.self)
        let object = try JSONSerialization.jsonObject(with: Data(withSchema.utf8)) as! [String: Any]
        XCTAssertEqual(Set(object.keys), ["schema", "schemaId", "devId", "capability", "resetFactory", "secKey",
                                          "stdTimeZone", "timeZone", "dstIntervals", "localKey"])
        XCTAssertNil(object["packetMaxSize"])
        XCTAssertEqual(object["capability"] as? Int, 5, "numbers stay numbers")
        XCTAssertEqual(object["resetFactory"] as? Bool, false)
        XCTAssertEqual((object["dstIntervals"] as? [Any])?.count, 0, "an array stays an array")
        XCTAssertEqual(object["localKey"] as? String, F.localKey)
        let without = String(decoding: TuyaBLEActivationJSON.activateInfo(result, needSchema: false), as: UTF8.self)
        XCTAssertFalse(without.contains("schema"))
        XCTAssertTrue(without.hasPrefix("{\"devId\""))
    }

    func testJSONQuotingEscapes() {
        XCTAssertEqual(TuyaBLEActivationJSON.quote("a\"b\\c\n\u{01}"), "\"a\\\"b\\\\c\\n\\u0001\"")
    }

    // MARK: Config

    func testConfigValidationNamesTheKey() throws {
        try F.config.validate()
        var config = F.config
        config.pairTrailerHex = "0g"
        XCTAssertThrowsError(try config.validate()) { XCTAssertEqual($0 as? TuyaBLEError, .invalidValue("pairTrailerHex")) }
        config = F.config
        config.tokenEnd = 2
        XCTAssertThrowsError(try config.validate()) { XCTAssertEqual($0 as? TuyaBLEError, .invalidValue("tokenEnd")) }
        config = F.config
        config.chunkTimeoutSeconds = .nan
        XCTAssertThrowsError(try config.validate()) { XCTAssertEqual($0 as? TuyaBLEError, .invalidValue("chunkTimeoutSeconds")) }
        config = F.config
        config.timeZoneStyle = "x"
        XCTAssertThrowsError(try config.validate())
        config = F.config
        config.deviceInfoMarker = 0x21
        XCTAssertThrowsError(try config.validate())
        let data = try JSONEncoder().encode(F.config)
        XCTAssertEqual(try JSONDecoder().decode(TuyaBLEActivationConfig.self, from: data), F.config)
    }

    /// A typo in the shipped example would fail the whole app config: its `ble` dictionary must decode and validate.
    func testTheExamplePlistBleDictionaryDecodesAndValidates() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Config/TuyaCloud.example.plist")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        let section = try XCTUnwrap(plist?["tuyaBLEActivation"] as? [String: Any])
        let ble = try PropertyListSerialization.data(fromPropertyList: try XCTUnwrap(section["ble"]), format: .xml, options: 0)
        let config = try PropertyListDecoder().decode(TuyaBLEActivationConfig.self, from: ble)
        try config.validate()
        XCTAssertEqual(config.pairMarker, 1, "the default is the SDK 5.17.2 layout")
        XCTAssertEqual(config.pairTrailerHex, "")
    }

    func testTokenSubstringAndTimeZoneText() {
        let config = F.config
        XCTAssertEqual(config.activationToken("0123456789ab"), "23456789")
        XCTAssertEqual(config.activationToken("short"), "short", "a short token is sent whole")
        let singapore = TimeZone(secondsFromGMT: 8 * 3600)!
        let newfoundland = TimeZone(secondsFromGMT: -(3 * 3600 + 1800))!
        XCTAssertEqual(config.timeZoneText(singapore, at: Date()), "+08:00")
        XCTAssertEqual(config.timeZoneText(newfoundland, at: Date()), "-03:30")
        var named = config
        named.timeZoneStyle = "identifier"
        XCTAssertEqual(named.timeZoneText(TimeZone(identifier: "Asia/Singapore")!, at: Date()), "Asia/Singapore")
    }

    func testPairLayoutAndHandshakeComeFromConfig() {
        var config = F.config
        config.pairMarker = 5
        config.pairTrailerHex = "020001"
        XCTAssertEqual(config.pairLayout, TuyaBLEActivationPairLayout(marker: 5, trailer: [2, 0, 1]))
        XCTAssertEqual(config.handshake, TuyaBLEHandshake())
        config.deviceInfoMarker = 0x20
        config.deviceInfoCapacity = 243
        XCTAssertEqual(config.handshake, TuyaBLEHandshake(deviceInfoMarker: 0x20, deviceInfoCapacity: 243))
    }
}
