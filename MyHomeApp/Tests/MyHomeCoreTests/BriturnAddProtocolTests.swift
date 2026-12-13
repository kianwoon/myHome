import XCTest
@testable import BriturnBLE

/// Frames, replies and advert fields of the Briturn add-device protocol (fake ids only).
final class BriturnAddProtocolTests: XCTestCase {
    private func frame(_ command: UInt8, _ payload: [UInt8], version: UInt8 = 0, seq: UInt8 = 5) -> [UInt8] {
        BriturnFrame.encode(command: command, payload: payload, seq: seq, version: version, maxPacket: 512)[0]
    }

    // MARK: frames

    func testNetStateRequestMatchesTheOpenSourceQuery() {
        // 00 05 80 00 00 02 03 07 22 22 : cmd 7 with the payload `""` (doc section 3.2 cross-check).
        XCTAssertEqual(frame(BriturnCommand.netState, BriturnProvisionPayload.emptyJSONString),
                       [0x00, 0x05, 0x80, 0x00, 0x00, 0x02, 0x03, 0x07, 0x22, 0x22])
    }

    func testNewerHeaderIsNineBytesWithTwoByteLength() {
        XCTAssertEqual(frame(BriturnCommand.netState, BriturnProvisionPayload.emptyJSONString, version: 1),
                       [0x01, 0x05, 0x80, 0x00, 0x00, 0x02, 0x00, 0x03, 0x07, 0x22, 0x22])
    }

    func testEveryCommandIdLandsInTheCommandByte() {
        let commands: [UInt8] = [BriturnCommand.wifiList, BriturnCommand.disconnectWifi, BriturnCommand.wifiState,
                                 BriturnCommand.setRouter, BriturnCommand.setServer, BriturnCommand.netState,
                                 BriturnCommand.reset, BriturnCommand.netType, BriturnCommand.netTypeProtocol2,
                                 BriturnCommand.extendedAttributes, BriturnCommand.supportedCommands]
        XCTAssertEqual(commands, [1, 2, 3, 4, 5, 7, 8, 9, 28, 30, 31])
        for command in commands {
            XCTAssertEqual(frame(command, [])[7], command)
            XCTAssertEqual(frame(command, [], version: 1)[8], command)
        }
        XCTAssertEqual(frame(BriturnCommand.extendedAttributes, []), [0x00, 0x05, 0x80, 0x00, 0x00, 0x00, 0x01, 30])
    }

    func testSetRouterBodyCarriesSsidPasswordAndBssidWithoutColons() throws {
        let body = BriturnProvisionPayload.setRouter(ssid: "Net", password: "pw", bssid: "aa:bb:cc:dd:ee:ff")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body)) as? [String: String])
        XCTAssertEqual(json, ["ssid": "Net", "password": "pw", "bssid": "aabbccddeeff"])
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(BriturnProvisionPayload.setRouter(ssid: "Net", password: "pw", bssid: nil))) as? [String: String])
        XCTAssertEqual(Set(plain.keys), ["ssid", "password"])
    }

    func testSetServerBodyOmitsAppWhenNotConfigured() throws {
        let numeric = BriturnProvisionPayload.setServer(ip: "192.0.2.1", port: 8000, uuid: "abc", app: "34")
        let appObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(numeric)) as? [String: Any])
        XCTAssertEqual(appObject["app"] as? Int, 34)   // a number, as Briturn's app sends it
        let body = BriturnProvisionPayload.setServer(ip: "192.0.2.1", port: 8000, uuid: "abc", app: nil)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body)) as? [String: Any])
        XCTAssertEqual(json["ip"] as? String, "192.0.2.1")
        XCTAssertEqual(json["port"] as? Int, 8000)
        XCTAssertEqual(json["uuid"] as? String, "abc")
        XCTAssertNil(json["app"])
        let withApp = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(BriturnProvisionPayload.setServer(ip: "a", port: 1, uuid: "u", app: "x"))) as? [String: Any])
        XCTAssertEqual(withApp["app"] as? String, "x")
    }

    func testNetTypePayloads() throws {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(BriturnProvisionPayload.netType())) as? [String: Int])
        XCTAssertEqual(json, ["netType": 2])
        XCTAssertEqual(BriturnProvisionPayload.netTypeProtocol2(), [0x02])
    }

    func testWriteVersionFollowsTheAdvertBleVersion() {
        XCTAssertEqual(BriturnFrame.writeVersion(bleVersion: 7), 0)
        XCTAssertEqual(BriturnFrame.writeVersion(bleVersion: 8), 1)
        XCTAssertEqual(BriturnFrame.writeVersion(bleVersion: nil), 0)
    }

    func testLongPayloadSplitsToTheWriteSizeAndReassembles() {
        let payload = (0..<300).map { UInt8($0 % 251) }
        for version in [UInt8(0), 1] {
            let frames = BriturnFrame.encode(command: 1, payload: payload, seq: 9, version: version, maxPacket: 100)
            XCTAssertGreaterThan(frames.count, 1)
            XCTAssertTrue(frames.allSatisfy { $0.count <= 100 })
            var decoder = BriturnFrameDecoder()
            var message: BriturnFrameDecoder.Message?
            for (index, part) in frames.enumerated() {
                let out = decoder.feed(part)
                if index < frames.count - 1 { XCTAssertNil(out) } else { message = out }
            }
            XCTAssertEqual(message?.command, 1)
            XCTAssertEqual(message?.payload, payload)
            XCTAssertEqual(message?.version, version)
        }
    }

    func testDecoderReadsASingleFrameReply() {
        var decoder = BriturnFrameDecoder()
        let reply = Array(#"{"code":0}"#.utf8)
        let message = decoder.feed(frame(3, reply))
        XCTAssertEqual(message, BriturnFrameDecoder.Message(command: 3, payload: reply, version: 0))
    }

    // MARK: replies

    func testNetStateKeepsNonSecretFieldsOnly() throws {
        let reply = Array(#"{"code":0,"payload":{"MAC":"AA:BB:CC:00:11:22","MID":"M1","lver":3,"time":12,"aesVer":1,"iconFlage":2,"LANcode":0,"WANcode":4,"uuid":"u1","mskey":"SECRET1","mspwd":"SECRET2","msltk":"SECRET3"}}"#.utf8)
        let state = try XCTUnwrap(BriturnReplyParser.netState(reply))
        XCTAssertTrue(state.isSuccess)
        XCTAssertEqual(state.mac, "AA:BB:CC:00:11:22")
        XCTAssertEqual(state.moduleID, "M1")
        XCTAssertEqual(state.secondsSincePowerOn, 12)
        XCTAssertEqual(state.wanCode, 4)
        XCTAssertEqual(state.uuid, "u1")
        XCTAssertTrue(state.keys.contains("mskey"))   // names only
        let cloud = state.cloudFields()
        XCTAssertEqual(cloud["moduleId"] as? String, "M1")
        XCTAssertEqual(cloud["firmwareVer"] as? Int, 3)   // cmd 7 lver is the cloud's firmwareVer
        XCTAssertNil(cloud["version"])
        XCTAssertEqual(cloud["iconFlag"] as? Int, 2)
        XCTAssertEqual(cloud["aesVer"] as? Int, 1)
        XCTAssertFalse(String(describing: state).contains("SECRET"))
        XCTAssertFalse(cloud.keys.contains { $0.hasPrefix("ms") })
    }

    func testWifiStateAndCode() {
        let reply = Array(#"{"code":0,"payload":{"state":6}}"#.utf8)
        XCTAssertEqual(BriturnReplyParser.wifiState(reply), 6)
        XCTAssertEqual(BriturnReplyParser.code(reply), 0)
        XCTAssertNil(BriturnReplyParser.wifiState([0x01, 0x02]))
    }

    func testWifiListParsesSsidBssidAndReading() throws {
        let reply = Array(#"{"code":0,"payload":[{"s":"Home","b":"aa:bb:cc:dd:ee:ff","r":-61,"a":3},{"s":"","r":-40},{"s":"Far","r":-80}]}"#.utf8)
        let list = try XCTUnwrap(BriturnReplyParser.wifiList(reply))
        XCTAssertEqual(list.map(\.ssid), ["Home", "Far"])
        XCTAssertEqual(list[0].rssi, -61)
        XCTAssertEqual(list[0].a, 3)
        XCTAssertEqual(list[0].bssid, "aa:bb:cc:dd:ee:ff")
        // A list nested one level down is found too.
        let nested = Array(#"{"code":0,"payload":{"list":[{"s":"X"}]}}"#.utf8)
        XCTAssertEqual(BriturnReplyParser.wifiList(nested)?.map(\.ssid), ["X"])
    }

    func testSupportedCommandsAndBluetoothOnlyDetection() {
        let hexStrings = Array(#"{"code":0,"payload":["01","03","09","1e"]}"#.utf8)
        let ids = BriturnReplyParser.supportedCommands(hexStrings)
        XCTAssertEqual(ids, [1, 3, 9, 30])
        XCTAssertTrue(BriturnReplyParser.supportsBluetoothOnly(ids))
        XCTAssertEqual(BriturnReplyParser.supportedCommands([1, 3, 28]), [1, 3, 28])
        XCTAssertTrue(BriturnReplyParser.supportsBluetoothOnly([1, 3, 28]))
        XCTAssertFalse(BriturnReplyParser.supportsBluetoothOnly([1, 3, 4, 5, 7]))
        XCTAssertEqual(BriturnReplyParser.supportedCommands(Array("[1,9]".utf8)), [1, 9])
    }

    func testExtendedAttributesTLV() {
        let bytes: [UInt8] = [0x00, 0x01, 0x00, 0x02, 0xAA, 0xBB, 0x00, 0x05, 0x00, 0x01, 0x01, 0x00, 0x09, 0x00, 0x09]
        let attributes = BriturnReplyParser.extendedAttributes(bytes)
        XCTAssertEqual(attributes.map(\.type), [1, 5])   // the last entry is truncated and dropped
        XCTAssertEqual(attributes[0].value, [0xAA, 0xBB])
    }

    // MARK: advert

    func testAdvertFieldsAreReadFromTheManufacturerBlob() throws {
        var blob: [UInt8] = [0x00, 0x5A, 0x4C, 0x08, 0xAA, 0xBB, 0xCC, 0x00, 0x11, 0x22, 0x00, 0x5F, 0x0A, 0x02, 0x04, 0x00]
        blob += [UInt8](repeating: 0, count: 14)
        let info = try XCTUnwrap(BLEAdvertInfo.parse(Data(blob)))
        XCTAssertEqual(info.sta, 0)
        XCTAssertEqual(info.manufacturerID, 0x5A4C)
        XCTAssertEqual(info.bleVersion, 8)
        XCTAssertEqual(info.mac, "aabbcc001122")
        XCTAssertEqual(info.macWithColons, "AA:BB:CC:00:11:22")
        XCTAssertEqual(info.productID, 95)
        XCTAssertEqual(info.firmwareVersion, (1 << 8) | 0x0A)   // byte 14 >> 2 = 1
        XCTAssertEqual(info.checkKeyFlag, 0)
        XCTAssertNil(BLEAdvertInfo.parse(Data([0x00, 0x07, 0x00])))
    }
}
