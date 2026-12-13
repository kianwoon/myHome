import XCTest
@testable import TuyaBLE

/// Protocol 4 (FD50) and Security V2, pure parts: advert decode, credentials, key schedule,
/// frame bytes, report and write codecs, GATT pair selection. Vectors are synthetic
/// (gen_vectors.py, fake keys and uuid).
final class TuyaBLEProtocol4Tests: XCTestCase {
    private let vectors = Vectors.shared
    private var v4: [String: Any] { vectors.json["v4"] as! [String: Any] }
    private var adverts: [String: Any] { v4["adverts"] as! [String: Any] }
    private func advertVector(_ name: String) -> [String: Any] { adverts[name] as! [String: Any] }
    private func section(_ name: String) -> [String: Any] { v4[name] as! [String: Any] }
    private var secKey: String { v4["secKey"] as! String }
    private var v2Credentials: TuyaBLECredentials {
        TuyaBLECredentials(deviceID: vectors.string("deviceID"), localKey: vectors.string("localKey"),
                           uuid: vectors.string("uuid"), secKey: secKey)
    }

    // MARK: - Advert decode

    private func decode(_ name: String) -> TuyaBLEAdvertDecoding {
        TuyaBLEAdvertDecoder.decode(v4Advertisement(advertVector(name)))
    }

    private func info(bound: Bool, supported: Bool, enabled: Bool, uuid: String? = nil) -> TuyaBLEAdvertDecoding {
        .protocol4(TuyaBLEV4AdvertInfo(deviceUUID: uuid ?? vectors.string("uuid"), bound: bound,
                                       securityV2Supported: supported, securityV2Enabled: enabled,
                                       productIDRaw: Array("fakepid4".utf8)))
    }

    func testBoundFanAdvertDecodesBitsAndUUID() {
        // Frame control 4b 0c: bound, Security V2 supported and enabled.
        XCTAssertEqual(decode("boundV2Enabled"), info(bound: true, supported: true, enabled: true))
    }

    func testSecurityV2BitsAreIndependent() {
        XCTAssertEqual(decode("unboundV2Supported"), info(bound: false, supported: true, enabled: false))
        XCTAssertEqual(decode("classic"), info(bound: false, supported: false, enabled: false))
    }

    func testPaddedUUIDAndProductKeyRecordDecode() {
        XCTAssertEqual(decode("paddedUUID"), info(bound: true, supported: true, enabled: true, uuid: "fakeuuid01234"))
        XCTAssertEqual(decode("productKey"), info(bound: true, supported: true, enabled: true))
    }

    func testServiceDataWithoutManufacturerDataIsIncompleteNotAnError() {
        let service = hex(adverts["incompleteServiceDataHex"] as! String)
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["FD50": service])), .protocol4Incomplete)
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["FD50": service], manufacturerData: [])),
                       .protocol4Incomplete)
        // The scan response arrives later and merges into the same advert: now it decodes.
        XCTAssertEqual(decode("boundV2Enabled"), info(bound: true, supported: true, enabled: true))
    }

    func testCompressedIdentityIsUnsupported() {
        XCTAssertEqual(decode("compressed"), .unsupported(.compressedIdentity))
    }

    func testBeaconsAndOtherVersionsAreUnsupportedWithOrWithoutScanResponse() {
        let beacon = hex(adverts["beaconServiceDataHex"] as! String)
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["FD50": beacon])), .unsupported(.newAdvertLayout))
        let withResponse = advertVector("boundV2Enabled").bytes("manufacturerHex")
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["FD50": beacon], manufacturerData: withResponse)),
                       .unsupported(.newAdvertLayout))
        let v5 = hex(adverts["v5ServiceDataHex"] as! String)
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["FD50": v5])), .unsupported(.protocolVersion(5)))
        XCTAssertEqual(decode("v5"), .unsupported(.protocolVersion(5)))
    }

    func testMalformedIdentityRecordsAreUnsupported() {
        let good = advertVector("boundV2Enabled").bytes("serviceDataHex")
        let mfr = advertVector("boundV2Enabled").bytes("manufacturerHex")
        func decodeService(_ service: [UInt8]) -> TuyaBLEAdvertDecoding {
            TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["FD50": service], manufacturerData: mfr))
        }
        var badType = good; badType[2] = 2
        var zeroLength = good; zeroLength[3] = 0
        var tooLong = good; tooLong[3] = 17
        XCTAssertEqual(decodeService(badType), .unsupported(.newAdvertLayout))
        XCTAssertEqual(decodeService(zeroLength), .unsupported(.newAdvertLayout))
        XCTAssertEqual(decodeService(tooLong), .unsupported(.newAdvertLayout))
        XCTAssertEqual(decodeService(Array(good.dropLast())), .unsupported(.newAdvertLayout), "product shorter than declared")
        XCTAssertEqual(decodeService(good + [0]), .unsupported(.newAdvertLayout), "trailing byte")
        XCTAssertEqual(decodeService(Array(good.prefix(3))), .unsupported(.newAdvertLayout))
    }

    func testDamagedManufacturerDataIsUndecodable() {
        let vector = advertVector("boundV2Enabled")
        let service = vector.bytes("serviceDataHex")
        let mfr = vector.bytes("manufacturerHex")
        func decodeMfr(_ data: [UInt8]) -> TuyaBLEAdvertDecoding {
            TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["FD50": service], manufacturerData: data))
        }
        XCTAssertEqual(decodeMfr(Array(mfr.dropLast())), .undecodable("manufacturer length"))
        XCTAssertEqual(decodeMfr(mfr + [0]), .undecodable("manufacturer length"))
        var foreign = mfr; foreign[0] = 0x4C
        XCTAssertEqual(decodeMfr(foreign), .undecodable("manufacturer data"))
        XCTAssertEqual(decodeMfr([0xD0]), .undecodable("manufacturer data"))
        // A damaged ciphertext block never yields the real uuid.
        var damaged = mfr; damaged[damaged.count - 1] ^= 0x55
        XCTAssertNotEqual(decodeMfr(damaged), info(bound: true, supported: true, enabled: true))
        // The key is the md5 of the whole service data: a different product id cannot decrypt it.
        var otherService = service; otherService[otherService.count - 1] ^= 1
        XCTAssertNotEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["FD50": otherService], manufacturerData: mfr)),
                          info(bound: true, supported: true, enabled: true))
    }

    func testFD50TakesPrecedenceOverA201() {
        let v3 = vectors.dict("adverts")["bound"] as! [String: Any]
        let fd50 = advertVector("boundV2Enabled")
        // Both service data present, FD50's manufacturer data: FD50 wins.
        let both = TuyaBLEAdvertisement(serviceData: ["A201": v3.bytes("serviceDataHex"), "FD50": fd50.bytes("serviceDataHex")],
                                        manufacturerData: fd50.bytes("manufacturerHex"))
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(both), info(bound: true, supported: true, enabled: true))
        // An unsupported FD50 record is not replaced by a stale classic record.
        let withV5 = TuyaBLEAdvertisement(serviceData: ["A201": v3.bytes("serviceDataHex"), "FD50": hex(adverts["v5ServiceDataHex"] as! String)],
                                          manufacturerData: v3.bytes("manufacturerHex"))
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(withV5), .unsupported(.protocolVersion(5)))
    }

    func testClassicAdvertsStillDecodeAsSupported() {
        let v3 = vectors.dict("adverts")["bound"] as! [String: Any]
        XCTAssertEqual(TuyaBLEAdvertDecoder.decode(TuyaBLEAdvertisement(serviceData: ["A201": v3.bytes("serviceDataHex")],
                                                                        manufacturerData: v3.bytes("manufacturerHex"))),
                       .supported(TuyaBLEAdvertInfo(bound: true, protocolVersion: 3, deviceUUID: vectors.string("uuid"))))
    }

    // MARK: - Pair payload: Security V2 extension

    func testPairPayloadExtensionOnlyForSecurityV2WithASecKey() {
        let classic = TuyaBLERequests.pairPayload(v2Credentials)
        XCTAssertEqual(classic.count, TuyaBLERequests.pairPayloadLength)
        XCTAssertEqual(TuyaBLERequests.pairPayload(v2Credentials, securityV2: false), classic)

        let expected = classic + TuyaBLERequests.v2PairMarker + v2Credentials.localKeyBytes
            + Array(secKey.utf8) + TuyaBLERequests.v2PairTrailer
        XCTAssertEqual(TuyaBLERequests.pairPayload(v2Credentials, securityV2: true), expected)

        let noSecKey = TuyaBLECredentials(deviceID: vectors.string("deviceID"), localKey: vectors.string("localKey"),
                                          uuid: vectors.string("uuid"))
        XCTAssertEqual(TuyaBLERequests.pairPayload(noSecKey, securityV2: true), TuyaBLERequests.pairPayload(noSecKey))
    }

    // MARK: - Credentials: secKey validation and redaction

    func testSecKeyMustBeExactlySixteenUTF8Bytes() {
        func credentials(_ secKey: String?) -> TuyaBLECredentials {
            TuyaBLECredentials(deviceID: "id", localKey: "abcdefghijklmnop", uuid: "u", secKey: secKey)
        }
        XCTAssertTrue(credentials(nil).isUsable)
        XCTAssertNil(credentials(nil).secKeyBytes)
        XCTAssertTrue(credentials(secKey).isUsable)
        XCTAssertEqual(credentials(secKey).secKeyBytes, Array(secKey.utf8))
        // Sixteen bytes, not sixteen characters.
        let multibyte = String(repeating: "\u{E9}", count: 8)
        XCTAssertEqual(multibyte.utf8.count, 16)
        XCTAssertTrue(credentials(multibyte).isUsable)
        for bad in ["", "short", String(secKey.dropLast()), secKey + "x", String(repeating: "\u{E9}", count: 16)] {
            let candidate = credentials(bad)
            XCTAssertFalse(candidate.isUsable, "\(bad.utf8.count) bytes must be rejected")
            XCTAssertFalse(candidate.secKeyIsValid)
            XCTAssertNil(candidate.secKeyBytes, "never truncated or padded")
        }
    }

    func testSessionRejectsInvalidSecKeyBeforeAnyRadioUse() async {
        let bad = TuyaBLECredentials(deviceID: "0123456789abcdef", localKey: "abcdefghijklmnop", uuid: "u", secKey: "too short")
        let device = FakeDevice(credentials: vectors.credentials, infoPayload: [], srand: vectors.srand)
        let transport = FakeTransport(reports: [], device: device)
        let config = TuyaBLEConfig(findTimeout: 0.2, connectTimeout: 1, responseTimeout: 1, confirmTimeout: 1)
        do {
            _ = try await TuyaBLESession.connect(credentials: bad, transport: transport, config: config, peripheralID: "p", protocolVersion: 4)
            XCTFail("expected invalidCredentials")
        } catch {
            XCTAssertEqual(error as? TuyaBLEError, .invalidCredentials)
        }
        XCTAssertTrue(transport.connectedTo.isEmpty)
    }

    func testSecKeyIsRedactedEverywhere() {
        let credentials = v2Credentials
        var dumped = ""
        dump(credentials, to: &dumped)
        let keys = TuyaBLEKeys(credentials: credentials, security: .v2)
        var dumpedKeys = ""
        dump(keys, to: &dumpedKeys)
        let texts = [credentials.description, credentials.debugDescription, "\(credentials)", String(describing: credentials),
                     String(reflecting: credentials), dumped, keys.description, keys.debugDescription, dumpedKeys]
        for text in texts {
            XCTAssertFalse(text.contains(secKey), "secKey leaked")
            XCTAssertFalse(text.contains(vectors.string("localKey")), "localKey leaked")
        }
        XCTAssertTrue(credentials.description.contains("<redacted>"))
        XCTAssertEqual(Mirror(reflecting: credentials).children.count, 0)
        // A bad key is redacted too.
        let bad = TuyaBLECredentials(deviceID: "id", localKey: "abcdefghijklmnop", uuid: "u", secKey: "badkey-badkey")
        XCTAssertFalse(bad.description.contains("badkey-badkey"))
    }

    // MARK: - Key schedule and flags

    func testSecurityV2KeysAndFlags() {
        var keys = TuyaBLEKeys(credentials: v2Credentials, security: .v2)
        XCTAssertEqual(hexString(keys.login), v4["loginKeyV2Hex"] as? String)
        XCTAssertEqual(keys.security.loginFlag, 14)
        XCTAssertEqual(keys.security.sessionFlag, 15)
        keys.deriveSession(credentials: v2Credentials, srand: vectors.srand)
        XCTAssertEqual(hexString(keys.session ?? []), v4["sessionKeyV2Hex"] as? String)
    }

    func testClassicKeysIgnoreTheSecKey() {
        var keys = TuyaBLEKeys(credentials: v2Credentials, security: .classic)
        XCTAssertEqual(hexString(keys.login), vectors.string("loginKeyHex"))
        keys.deriveSession(credentials: v2Credentials, srand: vectors.srand)
        XCTAssertEqual(hexString(keys.session ?? []), vectors.string("sessionKeyHex"))
        XCTAssertEqual(keys.security.loginFlag, 4)
        XCTAssertEqual(keys.security.sessionFlag, 5)
    }

    // MARK: - Frames

    private func request(_ name: String, keys: TuyaBLEKeys, version: UInt8, code: TuyaBLECode = .deviceInfo, payload: [UInt8]) throws {
        let vector = section(name)
        let message = TuyaBLEMessage(seq: UInt32(vector["seq"] as! Int), responseTo: 0, code: code, payload: payload)
        let body = try TuyaBLEMessageCodec.seal(message, keys: keys, iv: vector.bytes("ivHex"))
        XCTAssertEqual(hexString(body), vector["encryptedHex"] as? String)
        let fragments = TuyaBLEWire.fragment(body, protocolVersion: version)
        XCTAssertEqual(fragments.map(hexString), (vector["fragmentsHex"] as! [String]))
    }

    func testDeviceInfoRequestVariantsMatchTheReference() throws {
        let keys = TuyaBLEKeys(credentials: v2Credentials, security: .v2)
        // Default: marker 0x40, 20-byte capacity, flag 14.
        let defaults = TuyaBLEHandshake()
        XCTAssertEqual(defaults.deviceInfoPayload, [0x00, 0x14])
        XCTAssertEqual(defaults.deviceInfoHeaderVersion, 4)
        try request("deviceInfoRequest", keys: keys, version: defaults.deviceInfoHeaderVersion, payload: defaults.deviceInfoPayload)
        // The Tuya app's variant: marker 0x20, capacity 243.
        let app = TuyaBLEHandshake(deviceInfoMarker: 0x20, deviceInfoCapacity: 0xF3)
        XCTAssertEqual(app.deviceInfoPayload, [0x00, 0xF3])
        XCTAssertEqual(app.deviceInfoHeaderVersion, 2)
        try request("deviceInfoRequestApp", keys: keys, version: app.deviceInfoHeaderVersion, payload: app.deviceInfoPayload)
        // Protocol 4 without a secKey: classic login flag 4.
        let classic = TuyaBLEKeys(credentials: vectors.credentials, security: .classic)
        try request("deviceInfoRequestClassic", keys: classic, version: 4, payload: defaults.deviceInfoPayload)
    }

    func testDefaultHandshakeIsDerivedFromTheWireConstants() {
        XCTAssertEqual(TuyaBLEHandshake().deviceInfoMarker, TuyaBLEWire.defaultDeviceInfoMarker)
        XCTAssertEqual(TuyaBLEHandshake().deviceInfoCapacity, UInt16(TuyaBLEWire.fragmentSize))
    }

    func testHandshakeMarkerMustBeAVersionNibble() {
        XCTAssertNoThrow(try TuyaBLEHandshake(deviceInfoMarker: 0x40).validate())
        XCTAssertNoThrow(try TuyaBLEHandshake(deviceInfoMarker: 0x20).validate())
        for bad: UInt8 in [0x00, 0x01, 0x41, 0x4F] {
            XCTAssertThrowsError(try TuyaBLEHandshake(deviceInfoMarker: bad).validate(), "marker \(bad)")
        }
    }

    func testDeviceInfoReplyOpensUnderTheLoginFlagAndReportsBound() throws {
        let vector = section("deviceInfoReply")
        let keys = TuyaBLEKeys(credentials: v2Credentials, security: .v2)
        var reassembler = TuyaBLEReassembler()
        var frame: TuyaBLEFrame?
        for fragment in vector.fragments("fragmentsHex") { frame = try reassembler.feed(fragment) }
        XCTAssertEqual(frame?.protocolVersion, 4)
        XCTAssertEqual(frame?.body.first, 14)
        let message = try TuyaBLEMessageCodec.open(try XCTUnwrap(frame).body, keys: keys)
        XCTAssertEqual(hexString(message.payload), vector["payloadHex"] as? String)
        let info = try TuyaBLEDeviceInfo(payload: message.payload)
        XCTAssertEqual(info.protocolVersion, 4)
        XCTAssertTrue(info.bound)
        XCTAssertEqual(info.srand, vectors.srand)
        XCTAssertFalse(try TuyaBLEDeviceInfo(payload: vector.bytes("unboundPayloadHex")).bound)
        // A classic-keyed session reports a flag it does not accept instead of guessing.
        let classic = TuyaBLEKeys(credentials: vectors.credentials, security: .classic)
        XCTAssertThrowsError(try TuyaBLEMessageCodec.open(try XCTUnwrap(frame).body, keys: classic)) { error in
            XCTAssertEqual(error as? TuyaBLEError, .unsupportedSecurityFlag(14))
        }
    }

    func testPairKeepsTheClassicFrameUnderTheV2SessionKey() throws {
        let vector = section("pairRequest")
        var keys = TuyaBLEKeys(credentials: v2Credentials, security: .v2)
        keys.deriveSession(credentials: v2Credentials, srand: vectors.srand)
        let payload = TuyaBLERequests.pairPayload(v2Credentials)
        XCTAssertEqual(payload.count, 44)
        // Not XCTAssertEqual: a failure would print the pair payload (key material).
        XCTAssertTrue(hexString(payload) == vector["payloadHex"] as? String, "pair payload differs from the vector")
        let body = try TuyaBLEMessageCodec.seal(TuyaBLEMessage(seq: 2, responseTo: 0, code: .pair, payload: payload), keys: keys,
                                                iv: vector.bytes("ivHex"))
        XCTAssertEqual(hexString(body), vector["encryptedHex"] as? String)
        XCTAssertEqual(body.first, 15)
    }

    // MARK: - Reports

    private func expectedDataPoints(_ cases: [[String: Any]]) -> [TuyaBLEDataPoint] {
        cases.map { entry in
            let id = UInt8(entry["id"] as! Int)
            switch entry["type"] as! String {
            case "bool": return TuyaBLEDataPoint(id: id, value: .bool(entry["value"] as! Bool))
            case "value": return TuyaBLEDataPoint(id: id, value: .value(entry["value"] as! Int))
            case "enum": return TuyaBLEDataPoint(id: id, value: .enum(entry["value"] as! Int))
            case "string": return TuyaBLEDataPoint(id: id, value: .string(entry["value"] as! String))
            case "raw": return TuyaBLEDataPoint(id: id, value: .raw(hex(entry["value"] as! String)))
            default: return TuyaBLEDataPoint(id: id, value: .bitmap(hex(entry["value"] as! String)))
            }
        }
    }

    private var reports: [String: Any] { section("reports") }
    private var reportDataPoints: [TuyaBLEDataPoint] { expectedDataPoints(reports["dataPoints"] as! [[String: Any]]) }

    func testReport8006ParsesWithTwoByteLengthsAndBuildsTheAck() throws {
        let report = try TuyaBLEV4Codec.parseReport(reports.bytes("report8006Hex"), timed: false)
        XCTAssertEqual(report.dataPoints, reportDataPoints)
        XCTAssertTrue(report.needsAck)
        XCTAssertEqual(hexString(report.ack), reports["ackHex"] as? String)
        XCTAssertEqual(hexString(report.header), reports["headerHex"] as? String)
    }

    func testReport8007SkipsEitherTimeBlock() throws {
        for name in ["report8007Hex", "report8007MillisHex"] {
            let report = try TuyaBLEV4Codec.parseReport(reports.bytes(name), timed: true)
            XCTAssertEqual(report.dataPoints, reportDataPoints, name)
            XCTAssertEqual(hexString(report.ack), reports["ackHex"] as? String, name)
        }
    }

    func testNoAckBitSuppressesTheAcknowledgement() throws {
        let report = try TuyaBLEV4Codec.parseReport(reports.bytes("report8006NoAckHex"), timed: false)
        XCTAssertFalse(report.needsAck)
        XCTAssertEqual(report.dataPoints, reportDataPoints)
    }

    func testValueWidthsAndSignedness() throws {
        let header = reports.bytes("headerHex")
        func parse(_ entry: [UInt8]) throws -> [TuyaBLEDataPoint] {
            try TuyaBLEV4Codec.parseReport(header + entry, timed: false).dataPoints
        }
        XCTAssertEqual(try parse([3, 2, 0, 1, 0xFF]), [TuyaBLEDataPoint(id: 3, value: .value(-1))])
        XCTAssertEqual(try parse([3, 2, 0, 4, 0xFF, 0xFF, 0xFF, 0xD8]), [TuyaBLEDataPoint(id: 3, value: .value(-40))])
        XCTAssertEqual(try parse([6, 4, 0, 1, 0xC8]), [TuyaBLEDataPoint(id: 6, value: .enum(200))], "enum is unsigned")
        XCTAssertEqual(try parse([10, 5, 0, 4, 1, 2, 3, 4]), [TuyaBLEDataPoint(id: 10, value: .bitmap([1, 2, 3, 4]))])
        XCTAssertEqual(try parse([9, 0, 0, 0]), [TuyaBLEDataPoint(id: 9, value: .raw([]))], "raw may be empty")
    }

    func testMalformedReportsAreRejectedWhole() {
        let header = reports.bytes("headerHex")
        let good = reports.bytes("report8006Hex")
        func rejects(_ bytes: [UInt8], timed: Bool = false, _ label: String) {
            XCTAssertThrowsError(try TuyaBLEV4Codec.parseReport(bytes, timed: timed), label)
        }
        rejects(Array(header.prefix(6)), "short header")
        var wrongVersion = good; wrongVersion[0] = 1
        rejects(wrongVersion, "version must be 0")
        rejects(header, "no data points")
        rejects(Array(good.dropLast()), "last entry truncated")
        rejects(good + [0xAA], "trailing bytes after the last entry")
        rejects(good + [1, 1, 0], "trailing partial header")
        rejects(header + [1, 1, 0, 2, 1], "bool of two bytes")
        rejects(header + [1, 1, 0, 0], "bool of no bytes")
        rejects(header + [3, 2, 0, 3, 1, 2, 3], "value of three bytes")
        rejects(header + [6, 4, 0, 2, 0, 1], "enum of two bytes")
        rejects(header + [10, 5, 0, 3, 1, 2, 3], "bitmap of three bytes")
        rejects(header + [1, 9, 0, 1, 1], "unknown type")
        rejects(header + [1, 1, 0xFF, 0xFF, 1], "length beyond the frame")
        rejects(header + [3, 3, 0, 2, 0xC3, 0x28], "string that is not UTF-8")
        // One bad entry after good ones changes nothing: the whole report is rejected.
        rejects(good + [1, 1, 0, 2], "good entries then an entry whose value is missing")
        rejects(header + [9], timed: true, "time block missing")
        rejects(header + [7, 0, 0], timed: true, "unknown time type")
        rejects(header + [1, 0, 0], timed: true, "time block truncated")
    }

    // MARK: - Writes

    func testWrite0027EncodesVersionSeqAndTwoByteLengths() throws {
        let write = section("write")
        let dps = expectedDataPoints(write["dps"] as! [[String: Any]])
        let payload = try TuyaBLEV4Codec.encodeWrite(seq: UInt32(write["seq"] as! Int), dps)
        XCTAssertEqual(hexString(payload), write["payloadHex"] as? String)
        XCTAssertEqual(hexString(Array(payload.prefix(5))), write["headerHex"] as? String)
    }

    func testWriteRejectsWidthsAndOversizeValues() {
        XCTAssertThrowsError(try TuyaBLEV4Codec.encodeWrite(seq: 1, [TuyaBLEDataPoint(id: 1, value: .enum(300))]),
                             "an enum is one byte on the v4 wire")
        XCTAssertThrowsError(try TuyaBLEV4Codec.encodeWrite(seq: 1, [TuyaBLEDataPoint(id: 1, value: .bitmap([1, 2, 3]))]))
        XCTAssertThrowsError(try TuyaBLEV4Codec.encodeWrite(seq: 1, [TuyaBLEDataPoint(id: 1, value: .raw([UInt8](repeating: 0, count: 70_000)))]))
        XCTAssertNoThrow(try TuyaBLEV4Codec.encodeWrite(seq: 1, [TuyaBLEDataPoint(id: 1, value: .raw([UInt8](repeating: 0, count: 300)))]))
    }

    func testWriteResponseChecksHeaderEchoAndResult() throws {
        let write = section("write")
        let header = write.bytes("headerHex")
        XCTAssertNoThrow(try TuyaBLEV4Codec.checkWriteResponse(write.bytes("responseHex"), header: header))
        XCTAssertThrowsError(try TuyaBLEV4Codec.checkWriteResponse(write.bytes("rejectedResponseHex"), header: header)) { error in
            XCTAssertEqual(error as? TuyaBLEError, .writeRejected(1))
        }
        var wrongSeq = write.bytes("responseHex"); wrongSeq[4] ^= 1
        XCTAssertThrowsError(try TuyaBLEV4Codec.checkWriteResponse(wrongSeq, header: header))
        XCTAssertThrowsError(try TuyaBLEV4Codec.checkWriteResponse(Array(write.bytes("responseHex").dropLast()), header: header))
        XCTAssertThrowsError(try TuyaBLEV4Codec.checkWriteResponse(write.bytes("responseHex") + [0], header: header))
    }

    // MARK: - GATT pair selection

    func testFD50PairIsUsedOnlyWhenBothCharacteristicsAreOffered() {
        let notify = TuyaBLEWire.fd50NotifyCharacteristic
        let write = TuyaBLEWire.fd50WriteCharacteristic
        XCTAssertEqual(notify, "00000002-0000-1001-8001-00805F9B07D0")
        XCTAssertEqual(write, "00000001-0000-1001-8001-00805F9B07D0")
        let classic = TuyaBLEGATTPair(kind: .classic, notify: "2B10", write: "2B11")
        let fd50 = TuyaBLEGATTPair(kind: .fd50, notify: notify, write: write)
        XCTAssertEqual(TuyaBLEGATT.select(protocolVersion: 4, offered: [notify, write, "2B10", "2B11"]), fd50)
        XCTAssertEqual(TuyaBLEGATT.select(protocolVersion: 4, offered: [notify, write]), fd50)
        XCTAssertEqual(TuyaBLEGATT.select(protocolVersion: 4, offered: [notify, "2B10", "2B11"]), classic)
        XCTAssertEqual(TuyaBLEGATT.select(protocolVersion: 4, offered: [write, "2B10", "2B11"]), classic)
        XCTAssertEqual(TuyaBLEGATT.select(protocolVersion: 4, offered: ["2B10", "2B11"]), classic)
        XCTAssertEqual(TuyaBLEGATT.select(protocolVersion: 4, offered: []), classic)
        // Protocol 3 never looks at the FD50 pair.
        XCTAssertEqual(TuyaBLEGATT.select(protocolVersion: 3, offered: [notify, write, "2B10", "2B11"]), classic)
    }

    func testTransportDefaultForwardsToTheTwoArgumentConnect() async throws {
        // A transport that only implements the classic connect still works for any protocol.
        final class Classic: TuyaBLETransport, @unchecked Sendable {
            let device: FakeDevice
            var calls = 0
            init(_ device: FakeDevice) { self.device = device }
            func adverts() -> AsyncStream<TuyaBLEAdvertReport> { AsyncStream { _ in } }
            func connect(_ peripheralID: String, timeout: TimeInterval) async throws -> TuyaBLELink { calls += 1; return device }
        }
        let transport = Classic(FakeDevice(credentials: vectors.credentials, infoPayload: [], srand: vectors.srand))
        _ = try await transport.connect("p", timeout: 1, protocolVersion: 4)
        XCTAssertEqual(transport.calls, 1)
    }
}
