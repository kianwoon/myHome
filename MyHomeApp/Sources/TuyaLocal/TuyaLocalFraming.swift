import Foundation

/// One unpacked frame (tinytuya TuyaMessage).
struct TuyaLocalMessage: Equatable {
    var seqno: UInt32
    var cmd: UInt32
    /// Device return code; nil for a frame that carries none.
    var retcode: UInt32?
    /// Payload after the return code is stripped, still encrypted for 3.4.
    var payload: [UInt8]
    /// HMAC (55AA) or GCM tag (6699) verified.
    var integrityOK: Bool
}

enum TuyaLocalFrameKind: Equatable {
    case frame55AA
    case frame6699
}

/// Parsed frame header (tinytuya TuyaHeader).
struct TuyaLocalHeader: Equatable {
    var kind: TuyaLocalFrameKind
    var seqno: UInt32
    var cmd: UInt32
    var length: Int
    /// Header + body (+ footer for 6699): how many bytes the frame occupies.
    var totalLength: Int
}

/// 55AA (3.4, HMAC-SHA256 trailer) and 6699 (3.5, AES-GCM) framing, ported
/// from tinytuya/core/message_helper.py pack_message / parse_header /
/// unpack_message. All integers are big-endian.
enum TuyaLocalFraming {
    // MARK: - Pack

    /// 3.4 client frame: header, payload, HMAC-SHA256(key) over both, footer.
    /// `payload` is already encrypted. Client frames carry no return code.
    static func pack55AA(seqno: UInt32, cmd: UInt32, payload: [UInt8], hmacKey: [UInt8]) -> [UInt8] {
        let length = payload.count + TuyaLocalCrypto.hmacSize + TuyaLocalFrame.suffixSize
        var data = TuyaLocalFrame.prefix55AA
        data += be32(seqno) + be32(cmd) + be32(UInt32(length)) + payload
        data += TuyaLocalCrypto.hmac(data, key: hmacKey)
        return data + TuyaLocalFrame.suffix55AA
    }

    /// 3.5 client frame: header, IV, AES-GCM ciphertext, tag, footer. The 14
    /// bytes after the prefix (unknown, seqno, cmd, length) are the AAD.
    /// `retcode` is written inside the ciphertext when given (device frames).
    static func pack6699(seqno: UInt32, cmd: UInt32, payload: [UInt8], key: [UInt8],
                         iv: [UInt8], retcode: UInt32? = nil) throws -> [UInt8] {
        let raw = (retcode.map { be32($0) } ?? []) + payload
        let length = raw.count + TuyaLocalCrypto.gcmIVSize + TuyaLocalCrypto.gcmTagSize
        let aad = be16(TuyaLocalFrame.unknown6699) + be32(seqno) + be32(cmd) + be32(UInt32(length))
        let sealed = try TuyaLocalCrypto.gcmSeal(raw, key: key, iv: iv, aad: aad)
        return TuyaLocalFrame.prefix6699 + aad + iv + sealed + TuyaLocalFrame.suffix6699
    }

    // MARK: - Unpack

    /// Reads the header from the first bytes of a frame; `bytes` must hold at
    /// least the header. A length above `maxPayloadBytes` is a desynced stream.
    static func parseHeader(_ bytes: [UInt8], maxPayloadBytes: Int) throws -> TuyaLocalHeader {
        guard bytes.count >= 4 else { throw TuyaLocalDecodeError(reason: "short header") }
        let prefix = Array(bytes[0..<4])
        let header: TuyaLocalHeader
        if prefix == TuyaLocalFrame.prefix55AA {
            guard bytes.count >= TuyaLocalFrame.header55AA else {
                throw TuyaLocalDecodeError(reason: "short header")
            }
            let length = Int(read32(bytes, 12))
            header = TuyaLocalHeader(kind: .frame55AA, seqno: read32(bytes, 4), cmd: read32(bytes, 8),
                                     length: length, totalLength: length + TuyaLocalFrame.header55AA)
        } else if prefix == TuyaLocalFrame.prefix6699 {
            guard bytes.count >= TuyaLocalFrame.header6699 else {
                throw TuyaLocalDecodeError(reason: "short header")
            }
            let length = Int(read32(bytes, 14))
            header = TuyaLocalHeader(kind: .frame6699, seqno: read32(bytes, 6), cmd: read32(bytes, 10),
                                     length: length,
                                     totalLength: length + TuyaLocalFrame.header6699 + TuyaLocalFrame.suffixSize)
        } else {
            throw TuyaLocalDecodeError(reason: "bad prefix")
        }
        guard header.length <= maxPayloadBytes else { throw TuyaLocalDecodeError(reason: "frame too long") }
        return header
    }

    /// Unpacks one whole frame. `key` is the HMAC key (55AA) or GCM key (6699):
    /// the real local key during negotiation, the session key afterwards.
    /// A failed GCM tag throws; a failed HMAC is reported through
    /// `integrityOK` so the caller decides (this port rejects it).
    static func unpack(_ data: [UInt8], key: [UInt8], maxPayloadBytes: Int) throws -> TuyaLocalMessage {
        let header = try parseHeader(data, maxPayloadBytes: maxPayloadBytes)
        guard data.count >= header.totalLength else { throw TuyaLocalDecodeError(reason: "short frame") }
        switch header.kind {
        case .frame55AA: return try unpack55AA(data, header: header, key: key)
        case .frame6699: return try unpack6699(data, header: header, key: key)
        }
    }

    private static func unpack55AA(_ data: [UInt8], header: TuyaLocalHeader, key: [UInt8]) throws -> TuyaLocalMessage {
        let trailer = TuyaLocalCrypto.hmacSize + TuyaLocalFrame.suffixSize
        guard header.length >= TuyaLocalFrame.retcodeSize + trailer else {
            throw TuyaLocalDecodeError(reason: "short frame")
        }
        let macStart = header.totalLength - trailer
        let retcode = read32(data, TuyaLocalFrame.header55AA)
        let payload = Array(data[(TuyaLocalFrame.header55AA + TuyaLocalFrame.retcodeSize)..<macStart])
        let expected = TuyaLocalCrypto.hmac(Array(data[0..<macStart]), key: key)
        let received = Array(data[macStart..<(macStart + TuyaLocalCrypto.hmacSize)])
        return TuyaLocalMessage(seqno: header.seqno, cmd: header.cmd, retcode: retcode, payload: payload,
                                integrityOK: TuyaLocalCrypto.constantTimeEqual(expected, received))
    }

    private static func unpack6699(_ data: [UInt8], header: TuyaLocalHeader, key: [UInt8]) throws -> TuyaLocalMessage {
        let overhead = TuyaLocalCrypto.gcmIVSize + TuyaLocalCrypto.gcmTagSize
        guard header.length >= overhead + TuyaLocalFrame.retcodeSize else {
            throw TuyaLocalDecodeError(reason: "short frame")
        }
        let bodyStart = TuyaLocalFrame.header6699
        let ivEnd = bodyStart + TuyaLocalCrypto.gcmIVSize
        let tagStart = bodyStart + header.length - TuyaLocalCrypto.gcmTagSize
        let plain = try TuyaLocalCrypto.gcmOpen(
            Array(data[ivEnd..<tagStart]), tag: Array(data[tagStart..<(tagStart + TuyaLocalCrypto.gcmTagSize)]),
            key: key, iv: Array(data[bodyStart..<ivEnd]), aad: Array(data[4..<bodyStart]))
        guard plain.count >= TuyaLocalFrame.retcodeSize else { throw TuyaLocalDecodeError(reason: "no retcode") }
        return TuyaLocalMessage(seqno: header.seqno, cmd: header.cmd, retcode: read32(plain, 0),
                                payload: Array(plain[TuyaLocalFrame.retcodeSize...]), integrityOK: true)
    }

    // MARK: - Integers

    static func be32(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]
    }

    static func be16(_ value: UInt16) -> [UInt8] {
        [UInt8(value >> 8), UInt8(value & 0xff)]
    }

    static func read32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        bytes[offset..<(offset + 4)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }
}
