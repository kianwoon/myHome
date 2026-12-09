import XCTest
@testable import TuyaBLE

/// Pure protocol layer against vectors generated from the ha_tuya_ble algorithms.
final class TuyaBLEProtocolTests: XCTestCase {
    private let vectors = Vectors.shared

    // MARK: - CRC, varint, fragments

    func testCRCMatchesModbusCheckValueAndGoldenCases() {
        let crc = vectors.dict("crc")
        // Independent anchor: the published CRC-16/MODBUS check value is 0x4B37.
        XCTAssertEqual(TuyaBLEWire.crc16(Array("123456789".utf8)), 0x4B37)
        XCTAssertEqual(Int(TuyaBLEWire.crc16(Array((crc["checkAscii"] as! String).utf8))), crc["checkCRC"] as! Int)
        for entry in crc["cases"] as! [[String: Any]] {
            XCTAssertEqual(Int(TuyaBLEWire.crc16(entry.bytes("hex"))), entry["crc"] as! Int)
        }
    }

    func testVarintMatchesGoldenAndRoundTrips() throws {
        for entry in vectors.json["varints"] as! [[String: Any]] {
            let value = entry["value"] as! Int
            let packed = TuyaBLEWire.packVarint(value)
            XCTAssertEqual(hexString(packed), entry["hex"] as? String)
            var position = 0
            XCTAssertEqual(try TuyaBLEWire.readVarint(packed, at: &position), value)
            XCTAssertEqual(position, packed.count)
        }
    }

    func testVarintRejectsTruncatedAndOverlong() {
        var position = 0
        XCTAssertThrowsError(try TuyaBLEWire.readVarint([0x80], at: &position))
        position = 0
        XCTAssertThrowsError(try TuyaBLEWire.readVarint([0x80, 0x80, 0x80, 0x80, 0x80, 0x01], at: &position))
    }

    func testFragmentSplitMatchesGoldenAndReassembles() throws {
        for key in ["deviceInfoRequest", "deviceInfoReply", "pairRequest", "sendDPsLong", "sendDPsOne", "report"] {
            let vector = vectors.dict(key)
            let body = vector.bytes("encryptedHex")
            let fragments = TuyaBLEWire.fragment(body, protocolVersion: 3)
            XCTAssertEqual(fragments.map(hexString), (vector["fragmentsHex"] as! [String]), key)
            XCTAssertTrue(fragments.allSatisfy { $0.count <= TuyaBLEWire.fragmentSize }, key)

            var reassembler = TuyaBLEReassembler()
            var frame: TuyaBLEFrame?
            for (index, fragment) in fragments.enumerated() {
                frame = try reassembler.feed(fragment)
                if index < fragments.count - 1 { XCTAssertNil(frame, key) }
            }
            XCTAssertEqual(frame?.body, body, key)
            XCTAssertEqual(frame?.protocolVersion, 3, key)
        }
    }

    func testLongBodyHasTwoByteLengthVarintInFirstFragment() {
        let vector = vectors.dict("sendDPsLong")
        let body = vector.bytes("encryptedHex")
        XCTAssertGreaterThanOrEqual(body.count, 128)
        let first = TuyaBLEWire.fragment(body, protocolVersion: 3)[0]
        // varint(0), two length bytes, version byte: 4 header bytes, so 16 data bytes.
        XCTAssertEqual(Array(first.prefix(4)), [0x00, 0x81, 0x01, 0x30])
        XCTAssertEqual(first.count, TuyaBLEWire.fragmentSize)
    }

    func testReassemblerRejectsOutOfOrderAndOverlongFrames() throws {
        let body = vectors.dict("pairRequest").bytes("encryptedHex")
        let fragments = TuyaBLEWire.fragment(body, protocolVersion: 3)
        var reassembler = TuyaBLEReassembler()
        _ = try reassembler.feed(fragments[0])
        XCTAssertThrowsError(try reassembler.feed(fragments[2])) // fragment 1 never arrived
        // The partial frame was dropped: a fresh frame starts cleanly.
        var complete: TuyaBLEFrame?
        for fragment in fragments { complete = try reassembler.feed(fragment) }
        XCTAssertEqual(complete?.body, body)

        var strict = TuyaBLEReassembler()
        let overlong = TuyaBLEWire.fragment(body + [0], protocolVersion: 3)
        // Declared length is body.count + 1 here, so tamper: declare less than is sent.
        var tampered = overlong
        tampered[0][1] = UInt8(body.count - 1)
        _ = try strict.feed(tampered[0])
        var threw = false
        do { for fragment in tampered.dropFirst() { _ = try strict.feed(fragment) } } catch { threw = true }
        XCTAssertTrue(threw)
    }

    // MARK: - Crypto and message codec

    func testKeyDerivationMatchesGolden() {
        let credentials = vectors.credentials
        var keys = TuyaBLEKeys(credentials: credentials)
        // Compare as booleans: a failure must not print key bytes.
        XCTAssertTrue(keys.login == vectors.bytes("loginKeyHex"))
        keys.deriveSession(credentials: credentials, srand: vectors.srand)
        XCTAssertTrue(keys.session == vectors.bytes("sessionKeyHex"))
    }

    func testDeviceInfoRequestBytes() throws {
        let vector = vectors.dict("deviceInfoRequest")
        let keys = TuyaBLEKeys(credentials: vectors.credentials)
        let message = TuyaBLEMessage(seq: 1, responseTo: 0, code: .deviceInfo, payload: [])
        let body = try TuyaBLEMessageCodec.seal(message, keys: keys, iv: vector.bytes("ivHex"))
        XCTAssertEqual(hexString(body), vector["encryptedHex"] as? String)
        XCTAssertEqual(body[0], TuyaBLEWire.securityFlagLogin)
    }

    func testSessionMessagesMatchGoldenAndRoundTrip() throws {
        let keys = deviceSideKeys(vectors.credentials, srand: vectors.srand)
        let dps = (vectors.dict("dataPoints")["cases"] as! [[String: Any]]).count
        XCTAssertEqual(dps, 10)
        let cases: [(String, UInt32, TuyaBLECode, [UInt8])] = [
            ("pairRequest", 2, .pair, TuyaBLERequests.pairPayload(vectors.credentials)),
            ("sendDPsOne", 4, .sendDPs, try TuyaBLEDPCodec.encode([TuyaBLEDataPoint(id: 1, value: .bool(true))])),
            ("sendDPsLong", 3, .sendDPs, try TuyaBLEDPCodec.encode((1...8).map { TuyaBLEDataPoint(id: UInt8($0), value: .string("xxxxxxxx")) })),
            ("report", 11, .receiveDP, try TuyaBLEDPCodec.encode([TuyaBLEDataPoint(id: 1, value: .bool(true)),
                                                                    TuyaBLEDataPoint(id: 3, value: .value(215))]))
        ]
        for (name, seq, code, payload) in cases {
            let vector = vectors.dict(name)
            XCTAssertEqual(hexString(payload), vector["payloadHex"] as? String, name)
            let message = TuyaBLEMessage(seq: seq, responseTo: 0, code: code, payload: payload)
            let body = try TuyaBLEMessageCodec.seal(message, keys: keys, iv: vector.bytes("ivHex"))
            XCTAssertEqual(hexString(body), vector["encryptedHex"] as? String, name)
            XCTAssertEqual(body[0], TuyaBLEWire.securityFlagSession, name)
            XCTAssertEqual(try TuyaBLEMessageCodec.open(body, keys: keys), message, name)
        }
    }

    func testOpenRejectsBadCRCUnknownFlagAndWrongKey() throws {
        let keys = deviceSideKeys(vectors.credentials, srand: vectors.srand)
        let body = vectors.dict("report").bytes("encryptedHex")
        var flipped = body
        flipped[body.count - 1] ^= 0xFF // last ciphertext block: corrupts the CRC bytes or padding
        XCTAssertThrowsError(try TuyaBLEMessageCodec.open(flipped, keys: keys))

        var unknownFlag = body
        unknownFlag[0] = 1 // the "auth key" flag is not supported here
        XCTAssertThrowsError(try TuyaBLEMessageCodec.open(unknownFlag, keys: keys)) { error in
            XCTAssertEqual(error as? TuyaBLEError, .unsupportedSecurityFlag(1))
        }

        let other = TuyaBLECredentials(deviceID: "x", localKey: "zyxwvutsrq", uuid: "y")
        XCTAssertThrowsError(try TuyaBLEMessageCodec.open(body, keys: deviceSideKeys(other, srand: vectors.srand)))

        // Session flag before a session key exists.
        XCTAssertThrowsError(try TuyaBLEMessageCodec.open(body, keys: TuyaBLEKeys(credentials: vectors.credentials))) { error in
            XCTAssertEqual(error as? TuyaBLEError, .decryptFailed)
        }
    }

    func testDeviceInfoReplyDecodesAndDerivesSessionKey() throws {
        let vector = vectors.dict("deviceInfoReply")
        var keys = TuyaBLEKeys(credentials: vectors.credentials)
        let message = try TuyaBLEMessageCodec.open(vector.bytes("encryptedHex"), keys: keys)
        XCTAssertEqual(message.code, .deviceInfo)
        XCTAssertEqual(message.seq, 7)
        XCTAssertEqual(message.responseTo, 1)
        XCTAssertEqual(hexString(message.payload), vector["payloadHex"] as? String)

        let info = try TuyaBLEDeviceInfo(payload: message.payload)
        XCTAssertEqual(info.deviceVersion, vector["deviceVersion"] as? String)
        XCTAssertEqual(info.protocolVersion, 3)
        XCTAssertEqual(info.protocolVersionText, vector["protocolVersionText"] as? String)
        XCTAssertEqual(info.hardwareVersion, vector["hardwareVersion"] as? String)
        XCTAssertEqual(info.bound, vector["bound"] as? Bool)
        XCTAssertFalse(String(describing: info).contains(hexString(info.srand)))

        keys.deriveSession(credentials: vectors.credentials, srand: info.srand)
        XCTAssertTrue(keys.session == vectors.bytes("sessionKeyHex"))
        XCTAssertThrowsError(try TuyaBLEDeviceInfo(payload: Array(message.payload.dropLast()))) { error in
            XCTAssertEqual(error as? TuyaBLEError, .deviceInfoInvalid)
        }
    }

    func testPairPayloadIsPaddedTo44Bytes() {
        let payload = TuyaBLERequests.pairPayload(vectors.credentials)
        XCTAssertEqual(payload.count, 44)
        XCTAssertEqual(Array(payload.prefix(16)), Array(vectors.credentials.uuid.utf8))
        // Key prefix only, never the whole key. Boolean compare: a failure must not print key bytes.
        XCTAssertTrue(Array(payload[16..<22]) == Array(vectors.credentials.localKey.prefix(6).utf8))
        XCTAssertTrue(Array(payload[22...]).prefix(16) == Array(vectors.credentials.deviceID.utf8)[...])
        XCTAssertEqual(Array(payload[38...]), [UInt8](repeating: 0, count: 6))
    }

    // MARK: - Data points

    func testDataPointEncodingMatchesGolden() throws {
        let section = vectors.dict("dataPoints")
        let cases = section["cases"] as! [[String: Any]]
        let dps = try cases.map { entry -> TuyaBLEDataPoint in
            let id = UInt8(entry["id"] as! Int)
            let value: TuyaBLEDPValue
            switch entry["type"] as! String {
            case "bool": value = .bool(entry["value"] as! Bool)
            case "value": value = .value(entry["value"] as! Int)
            case "string": value = .string(entry["value"] as! String)
            case "enum": value = .enum(entry["value"] as! Int)
            case "raw": value = .raw(hex(entry["value"] as! String))
            default: value = .bitmap(hex(entry["value"] as! String))
            }
            return TuyaBLEDataPoint(id: id, value: value)
        }
        let encoded = try TuyaBLEDPCodec.encode(dps)
        XCTAssertEqual(hexString(encoded), section["payloadHex"] as? String)
        XCTAssertEqual(try TuyaBLEDPCodec.decode(encoded), dps)
    }

    func testDataPointDecodeRejectsTruncationAndUnknownTypes() {
        XCTAssertThrowsError(try TuyaBLEDPCodec.decode([1, 1, 2, 0]))        // declared 2 bytes, 1 present
        XCTAssertThrowsError(try TuyaBLEDPCodec.decode([1, 9, 1, 0]))        // type 9 does not exist
        XCTAssertThrowsError(try TuyaBLEDPCodec.decode([1, 1]))              // header cut short
        XCTAssertEqual(try TuyaBLEDPCodec.decode([]), [])
    }

    func testDataPointEnumDecodesUnsignedAndEmptyStringIsLegal() throws {
        XCTAssertEqual(try TuyaBLEDPCodec.decode([1, 4, 1, 0xC8]), [TuyaBLEDataPoint(id: 1, value: .enum(200))])
        XCTAssertEqual(try TuyaBLEDPCodec.decode([2, 3, 0]), [TuyaBLEDataPoint(id: 2, value: .string(""))])
        XCTAssertThrowsError(try TuyaBLEDPCodec.encode([TuyaBLEDataPoint(id: 1, value: .enum(-1))]))
        XCTAssertThrowsError(try TuyaBLEDPCodec.encode([TuyaBLEDataPoint(id: 1, value: .value(Int(Int32.max) + 1))]))
    }

    func testJSONValueCoercionUsesDeviceReportedType() throws {
        XCTAssertEqual(try TuyaBLEDPValue(json: true, type: nil), .bool(true))
        XCTAssertEqual(try TuyaBLEDPValue(json: 21, type: nil), .value(21))
        XCTAssertEqual(try TuyaBLEDPValue(json: 2, type: .enum), .enum(2))
        XCTAssertEqual(try TuyaBLEDPValue(json: "hi", type: nil), .string("hi"))
        XCTAssertEqual(try TuyaBLEDPValue(json: "dead", type: .raw), .raw([0xDE, 0xAD]))
        XCTAssertThrowsError(try TuyaBLEDPValue(json: "yes", type: .bool))
        XCTAssertThrowsError(try TuyaBLEDPValue(json: -1, type: .enum))
        let parsed = try JSONSerialization.jsonObject(with: Data("true".utf8), options: [.fragmentsAllowed])
        XCTAssertEqual(try TuyaBLEDPValue(json: parsed, type: nil), .bool(true))
        let number = try JSONSerialization.jsonObject(with: Data("1".utf8), options: [.fragmentsAllowed])
        XCTAssertEqual(try TuyaBLEDPValue(json: number, type: nil), .value(1))
    }

    // MARK: - Adverts

    private func decode(_ vector: [String: Any]) -> TuyaBLEAdvertDecoding {
        TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["A201": vector.bytes("serviceDataHex")],
                                                         manufacturerData: vector.bytes("manufacturerHex")))
    }

    func testAdvertBoundAndUnboundDecodeToUUID() {
        let adverts = vectors.dict("adverts")
        let uuid = vectors.string("uuid")
        XCTAssertEqual(decode(adverts["bound"] as! [String: Any]),
                       .supported(TuyaBLEAdvertInfo(bound: true, protocolVersion: 3, deviceUUID: uuid)))
        XCTAssertEqual(decode(adverts["unbound"] as! [String: Any]),
                       .supported(TuyaBLEAdvertInfo(bound: false, protocolVersion: 3, deviceUUID: uuid)))
    }

    /// Service-data type 1 (seen on a live heater) carries the product id like type 0.
    func testAdvertServiceDataTypeOneDecodesLikeTypeZero() {
        var bound = vectors.dict("adverts")["bound"] as! [String: Any]
        var service = bound.bytes("serviceDataHex")
        service[0] = 1
        bound["serviceDataHex"] = service.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(decode(bound),
                       .supported(TuyaBLEAdvertInfo(bound: true, protocolVersion: 3, deviceUUID: vectors.string("uuid"))))
    }

    func testAdvertOtherVersionAndFD50AreUnsupportedNotGuessed() {
        XCTAssertEqual(decode(vectors.dict("adverts")["version2"] as! [String: Any]), .unsupported(.protocolVersion(2)))
        // FD50 service data that is not a protocol 4 record (its high nibble is the version) is
        // reported with that version; the full v4 decode is covered in TuyaBLEProtocol4Tests.
        let fd50 = TuyaBLEAdvertisement(serviceData: ["FD50": [1, 2, 3]])
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(fd50), .unsupported(.protocolVersion(0)))
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["FD50": []])), .unsupported(.newAdvertLayout))
        // FD50 listed only as a service UUID (no service data): recognised, not decodable.
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceUUIDs: ["FD50"])), .unsupported(.newAdvertLayout))
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["180F": [1]])), .notTuya)
    }

    func testAdvertWithMissingOrDamagedFieldsIsUndecodable() {
        let bound = vectors.dict("adverts")["bound"] as! [String: Any]
        let service = bound.bytes("serviceDataHex")
        let mfr = bound.bytes("manufacturerHex")
        // Fields arrive in separate callbacks: service data without manufacturer data.
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["A201": service])), .undecodable("manufacturer data"))
        // Ciphertext that is not a whole number of AES blocks.
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["A201": service], manufacturerData: Array(mfr.dropLast()))),
                       .undecodable("ciphertext"))
        // Wrong company id.
        var foreign = mfr
        foreign[0] = 0x4C
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["A201": service], manufacturerData: foreign)),
                       .undecodable("manufacturer data"))
        // Service data type byte that carries no product id (only 0 and 1 do).
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["A201": [2] + service.dropFirst()], manufacturerData: mfr)),
                       .undecodable("service data"))
        // Wrong product id decrypts to garbage that is not text.
        let wrong = TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["A201": [0, 1, 2, 3]], manufacturerData: mfr))
        if case .supported(let info) = wrong { XCTAssertNotEqual(info.deviceUUID, vectors.string("uuid")) }
    }

    // MARK: - Reassembler bound

    func testReassemblerCapsTheDeclaredLengthAtTheProtocolMaximum() throws {
        XCTAssertEqual(TuyaBLEWire.maxBodyLength, 1 + 16 + 65552)
        var reassembler = TuyaBLEReassembler()
        // Exactly the maximum is accepted as a declaration (the frame is simply incomplete).
        let atLimit = [0] + TuyaBLEWire.packVarint(TuyaBLEWire.maxBodyLength) + [0x30, 1, 2, 3]
        XCTAssertNil(try reassembler.feed(atLimit))
        var other = TuyaBLEReassembler()
        let over = [0] + TuyaBLEWire.packVarint(TuyaBLEWire.maxBodyLength + 1) + [0x30, 1, 2, 3]
        XCTAssertThrowsError(try other.feed(over)) { XCTAssertEqual($0 as? TuyaBLEError, .badFrame("declared length")) }
        // After the error the reassembler is clean and takes a normal frame.
        let normal = [0] + TuyaBLEWire.packVarint(2) + [0x30, 7, 8]
        XCTAssertEqual(try other.feed(normal)?.body, [7, 8])
    }

    // MARK: - Secrets

    func testNothingPrintsKeyMaterial() throws {
        let credentials = vectors.credentials
        var keys = TuyaBLEKeys(credentials: credentials)
        keys.deriveSession(credentials: credentials, srand: vectors.srand)
        let pair = TuyaBLERequests.pairPayload(credentials)
        let message = TuyaBLEMessage(seq: 2, responseTo: 0, code: .pair, payload: pair)
        let info = try TuyaBLEDeviceInfo(payload: vectors.dict("deviceInfoReply").bytes("payloadHex"))
        let values: [Any] = [credentials, keys, message, info]
        var printed: [String] = []
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            printed += [String(describing: value), String(reflecting: value), dumped]
        }
        // The key prefix "abcdef" is also a substring of the fake device id, so it is checked
        // through the whole key and the derived keys instead.
        let byteSecrets: [[UInt8]] = [Array(credentials.localKey.utf8), hex(vectors.string("loginKeyHex")),
                                      hex(vectors.string("sessionKeyHex")), pair, vectors.srand, credentials.keyPrefix]
        // Text forms: the raw text and hex. Decimal forms: "[97, 98]" (print) and, in a dump, one
        // "- 97" line per byte. Whitespace is normalised so a dump's indentation cannot hide a match.
        func squash(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        var secrets = [credentials.localKey] + byteSecrets.map(hexString)
        secrets += byteSecrets.map { "\($0)" }
        secrets += byteSecrets.map { $0.map { "- \($0)" }.joined(separator: " ") }
        // Positive control: the detector must fire on the unredacted forms, or a pass proves nothing.
        var plainDump = ""
        dump(Array(credentials.localKey.utf8), to: &plainDump)
        XCTAssertTrue(squash(plainDump).contains(squash(byteSecrets[0].map { "- \($0)" }.joined(separator: " "))))
        XCTAssertTrue(squash("\(byteSecrets[0])").contains(secrets[byteSecrets.count + 1]))
        for text in printed {
            let flat = squash(text)
            for secret in secrets { XCTAssertFalse(flat.contains(secret), "a printed value contained key material") }
        }
        let errors: [TuyaBLEError] = [.invalidCredentials, .decryptFailed, .crcMismatch, .timeout("x"), .pairRejected(1)]
        for error in errors { XCTAssertFalse(String(describing: error).contains(credentials.localKey)) }
    }
}
