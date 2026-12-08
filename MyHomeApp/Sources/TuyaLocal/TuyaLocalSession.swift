import Foundation

/// Encodes and decodes frames for one version under one key: the real local
/// key during negotiation, the derived session key afterwards. Ports
/// XenonDevice._encode_message and the frame half of _receive.
struct TuyaLocalCodec {
    let version: TuyaLocalVersion
    let key: [UInt8]
    let maxPayloadBytes: Int

    /// "3.x" + 12 zero bytes, put in front of commands outside
    /// `TuyaLocalCommand.withoutVersionHeader`.
    var versionHeader: [UInt8] {
        version.markerBytes + [UInt8](repeating: 0, count: TuyaLocalFrame.versionHeaderZeros)
    }

    /// Adds the version header when the command wants one, encrypts and frames.
    /// 3.4 pads and ECB-encrypts the payload; 3.5 draws a fresh 12-byte GCM IV
    /// from `randomBytes` (one draw per frame).
    func encode(seqno: UInt32, cmd: UInt32, payload: [UInt8],
                randomBytes: (Int) -> [UInt8]) throws -> [UInt8] {
        let body = TuyaLocalCommand.withoutVersionHeader.contains(cmd) ? payload : versionHeader + payload
        switch version {
        case .v34:
            let encrypted = try TuyaLocalCrypto.ecbEncrypt(body, key: key, pad: true)
            return TuyaLocalFraming.pack55AA(seqno: seqno, cmd: cmd, payload: encrypted, hmacKey: key)
        case .v35:
            return try TuyaLocalFraming.pack6699(seqno: seqno, cmd: cmd, payload: body, key: key,
                                                 iv: randomBytes(TuyaLocalCrypto.gcmIVSize))
        }
    }

    /// Unpacks a whole frame under this key. A bad HMAC or GCM tag throws:
    /// tinytuya only logs a bad HMAC, this port rejects it.
    func decode(frame: [UInt8]) throws -> TuyaLocalMessage {
        let message = try TuyaLocalFraming.unpack(frame, key: key, maxPayloadBytes: maxPayloadBytes)
        guard message.integrityOK else { throw TuyaLocalDecodeError(reason: "integrity check failed") }
        return message
    }

    /// The plaintext of a message payload: 3.4 decrypts the ECB payload (the
    /// version header is inside it); 3.5 was decrypted with the frame.
    func plaintext(of message: TuyaLocalMessage) throws -> [UInt8] {
        switch version {
        case .v34: return try TuyaLocalCrypto.ecbDecrypt(message.payload, key: key)
        case .v35: return message.payload
        }
    }
}

/// Session key negotiation (SESS_KEY_NEG_START / RESP / FINISH), ported from
/// XenonDevice._negotiate_session_key_generate_step_1 / _3 / _finalize.
/// The local nonce is passed in by the caller (an injected random source).
enum TuyaLocalNegotiation {
    static let nonceSize = 16

    /// What step 3 needs from the device's RESP message.
    struct Accepted: Equatable {
        /// SESS_KEY_NEG_FINISH payload: HMAC-SHA256(real key, device nonce).
        var finishPayload: [UInt8]
        var remoteNonce: [UInt8]
    }

    /// Validates the RESP message and builds FINISH. Returns nil on any
    /// failure (tinytuya returns False, which becomes error 914): wrong
    /// command, short or undecryptable payload, or a bad HMAC of our nonce.
    static func accept(response: TuyaLocalMessage, codec: TuyaLocalCodec, localNonce: [UInt8]) -> Accepted? {
        let macEnd = nonceSize + TuyaLocalCrypto.hmacSize
        guard response.cmd == TuyaLocalCommand.sessionKeyResponse, response.payload.count >= macEnd,
              let payload = try? codec.plaintext(of: response), payload.count >= macEnd else { return nil }
        let remoteNonce = Array(payload[0..<nonceSize])
        let expected = TuyaLocalCrypto.hmac(localNonce, key: codec.key)
        guard TuyaLocalCrypto.constantTimeEqual(expected, Array(payload[nonceSize..<macEnd])) else { return nil }
        return Accepted(finishPayload: TuyaLocalCrypto.hmac(remoteNonce, key: codec.key), remoteNonce: remoteNonce)
    }

    /// The session key: both nonces XORed, then encrypted under the real key.
    /// 3.4 uses AES-ECB without padding; 3.5 takes bytes 12..<28 of the GCM
    /// output keyed with IV = localNonce[0..<12] (i.e. the ciphertext block).
    static func sessionKey(version: TuyaLocalVersion, realKey: [UInt8],
                           localNonce: [UInt8], remoteNonce: [UInt8]) throws -> [UInt8] {
        let mixed = zip(localNonce, remoteNonce).map { $0 ^ $1 }
        switch version {
        case .v34:
            return try TuyaLocalCrypto.ecbEncrypt(mixed, key: realKey, pad: false)
        case .v35:
            let sealed = try TuyaLocalCrypto.gcmSeal(mixed, key: realKey,
                                                     iv: Array(localNonce[0..<TuyaLocalCrypto.gcmIVSize]), aad: [])
            return Array(sealed[0..<TuyaLocalCrypto.blockSize])
        }
    }
}
