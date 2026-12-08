import XCTest
@testable import TuyaLocal

final class TuyaLocalFramingTests: XCTestCase {
    private let versions: [TuyaLocalVersion] = [.v34, .v35]
    private var realKey: [UInt8] { Array(Vectors.key.utf8) }

    private func codec(_ version: TuyaLocalVersion, key: [UInt8]? = nil) -> TuyaLocalCodec {
        TuyaLocalCodec(version: version, key: key ?? realKey, maxPayloadBytes: 1440)
    }

    func testNegotiationFramesReproduceTinytuya() throws {
        for version in versions {
            let vector = Vectors.version(version)
            let draws = vector["randomDraws"].items.map { $0["hex"].bytes }
            let nonce = vector["localNonce"].bytes
            XCTAssertEqual(draws[0], nonce)
            var ivs = Array(draws.dropFirst())
            let draw: (Int) -> [UInt8] = { _ in ivs.removeFirst() }
            let negotiating = codec(version)

            let start = try negotiating.encode(seqno: 1, cmd: TuyaLocalCommand.sessionKeyStart, payload: nonce, randomBytes: draw)
            XCTAssertEqual(hexString(start), vector["frames"]["start"].text, "\(version) START")

            let response = try negotiating.decode(frame: vector["frames"]["deviceResp"].bytes)
            XCTAssertEqual(response.cmd, TuyaLocalCommand.sessionKeyResponse)
            XCTAssertEqual(response.retcode, 0)
            let accepted = try XCTUnwrap(TuyaLocalNegotiation.accept(response: response, codec: negotiating, localNonce: nonce))
            XCTAssertEqual(accepted.remoteNonce, vector["deviceNonce"].bytes)

            let finish = try negotiating.encode(seqno: 2, cmd: TuyaLocalCommand.sessionKeyFinish,
                                                payload: accepted.finishPayload, randomBytes: draw)
            XCTAssertEqual(hexString(finish), vector["frames"]["finish"].text, "\(version) FINISH")

            let sessionKey = try TuyaLocalNegotiation.sessionKey(version: version, realKey: realKey,
                                                                 localNonce: nonce, remoteNonce: accepted.remoteNonce)
            XCTAssertEqual(hexString(sessionKey), vector["sessionKey"].text, "\(version) session key")
        }
    }

    func testCommandFramesReproduceTinytuya() throws {
        for version in versions {
            let vector = Vectors.version(version)
            let session = codec(version, key: vector["sessionKey"].bytes)
            let iv = vector["randomDraws"].items.last?["hex"].bytes ?? []
            let query = TuyaLocalPayloads.dpQuery()
            XCTAssertEqual(String(decoding: query.payload, as: UTF8.self), "{}")
            XCTAssertEqual(try session.encode(seqno: 3, cmd: query.cmd, payload: query.payload, randomBytes: { _ in iv }).map { $0 },
                           vector["frames"]["dpQuery"].bytes, "\(version) DP_QUERY")

            let dps = TuyaLocalObject([("1", .bool(true)), ("2", .int(1000)), ("3", .string("two words")), ("21", .double(1.5))])
            let control = TuyaLocalPayloads.control(dps: dps, epochSeconds: Vectors.fixedTime)
            XCTAssertEqual(control.cmd, TuyaLocalCommand.controlNew)
            // tinytuya drops every space, including the one inside the string value
            XCTAssertEqual(String(decoding: control.payload, as: UTF8.self),
                           "{\"protocol\":5,\"t\":1700000000,\"data\":{\"dps\":{\"1\":true,\"2\":1000,\"3\":\"twowords\",\"21\":1.5}}}")
            XCTAssertEqual(try session.encode(seqno: 3, cmd: control.cmd, payload: control.payload, randomBytes: { _ in iv }).map { $0 },
                           vector["frames"]["control"].bytes, "\(version) CONTROL")
        }
    }

    func testTamperedFramesAreRejected() throws {
        for version in versions {
            let vector = Vectors.version(version)
            let session = codec(version, key: vector["sessionKey"].bytes)
            let frame = vector["scenarios"]["status_plain"]["deviceReplies"].items[0].bytes
            XCTAssertNoThrow(try session.decode(frame: frame))
            var tampered = frame
            tampered[tampered.count - 10] ^= 0x01 // inside the HMAC (3.4) or the tag (3.5)
            XCTAssertThrowsError(try session.decode(frame: tampered), "\(version)")
            // the right frame under the wrong key
            XCTAssertThrowsError(try codec(version, key: realKey).decode(frame: frame), "\(version)")
        }
    }

    func testHeaderParsingAndLimits() throws {
        let vector = Vectors.version(.v34)
        let frame = vector["frames"]["dpQuery"].bytes
        let header = try TuyaLocalFraming.parseHeader(frame, maxPayloadBytes: 1440)
        XCTAssertEqual(header.kind, .frame55AA)
        XCTAssertEqual(header.seqno, 3)
        XCTAssertEqual(header.cmd, TuyaLocalCommand.dpQueryNew)
        XCTAssertEqual(header.totalLength, frame.count)
        XCTAssertThrowsError(try TuyaLocalFraming.parseHeader(frame, maxPayloadBytes: 10), "oversize claim")
        XCTAssertThrowsError(try TuyaLocalFraming.parseHeader([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17], maxPayloadBytes: 1440))
        let header6699 = try TuyaLocalFraming.parseHeader(Vectors.version(.v35)["frames"]["dpQuery"].bytes, maxPayloadBytes: 1440)
        XCTAssertEqual(header6699.kind, .frame6699)
        XCTAssertEqual(header6699.totalLength, Vectors.version(.v35)["frames"]["dpQuery"].bytes.count)
    }

    func testFrameReaderSkipsLeadingGarbage() async throws {
        for version in versions {
            let frame = Vectors.version(version)["frames"]["dpQuery"].bytes
            let connection = ScriptedConnection(incoming: [[0x01, 0x02, 0x00, 0x00, 0x7f, 0x7f, 0x7f], frame])
            let read = try await TuyaLocalFrameReader.readFrame(from: connection, maxPayloadBytes: 1440)
            XCTAssertEqual(read, frame, "\(version)")
        }
    }

    func testEcbMatchesTinytuyaPaddingRules() throws {
        let key = realKey
        // aligned input gets a whole extra block, like tinytuya's _pad
        XCTAssertEqual(try TuyaLocalCrypto.ecbEncrypt([UInt8](repeating: 7, count: 16), key: key, pad: true).count, 32)
        XCTAssertEqual(try TuyaLocalCrypto.ecbEncrypt([1, 2, 3], key: key, pad: true).count, 16)
        XCTAssertThrowsError(try TuyaLocalCrypto.ecbEncrypt([1, 2, 3], key: key, pad: false))
        let round = try TuyaLocalCrypto.ecbDecrypt(try TuyaLocalCrypto.ecbEncrypt([1, 2, 3], key: key, pad: true), key: key)
        XCTAssertEqual(round, [1, 2, 3])
        XCTAssertThrowsError(try TuyaLocalCrypto.ecbDecrypt([UInt8](repeating: 0, count: 15), key: key))
    }
}
