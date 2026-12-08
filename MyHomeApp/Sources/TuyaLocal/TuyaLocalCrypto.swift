import CommonCrypto
import CryptoKit
import Foundation

/// AES and HMAC primitives for the 3.4 / 3.5 frames (tinytuya crypto_helper.py
/// and the hmac calls in message_helper.py). Keys are secrets: nothing here
/// logs, prints or stores one.
enum TuyaLocalCrypto {
    static let blockSize = 16
    static let gcmIVSize = 12
    static let gcmTagSize = 16
    static let hmacSize = 32

    // MARK: - AES-ECB (3.4 payloads and session key)

    /// AES-128-ECB. With `pad` the input gets PKCS7 padding (tinytuya `_pad`:
    /// a whole extra block when already aligned); without it the input must be
    /// a whole number of blocks.
    static func ecbEncrypt(_ input: [UInt8], key: [UInt8], pad: Bool) throws -> [UInt8] {
        guard key.count == blockSize, pad || input.count % blockSize == 0 else {
            throw TuyaLocalDecodeError(reason: "ecb input")
        }
        let options = CCOptions(kCCOptionECBMode) | (pad ? CCOptions(kCCOptionPKCS7Padding) : 0)
        return try run(CCOperation(kCCEncrypt), input, key: key, options: options,
                       capacity: input.count + blockSize)
    }

    /// AES-128-ECB decrypt, then tinytuya's lenient unpad: the last byte is the
    /// pad length (1...16) and is stripped without checking the pad bytes.
    static func ecbDecrypt(_ input: [UInt8], key: [UInt8]) throws -> [UInt8] {
        guard key.count == blockSize, input.count % blockSize == 0 else {
            throw TuyaLocalDecodeError(reason: "ecb length")
        }
        if input.isEmpty { throw TuyaLocalDecodeError(reason: "ecb empty") }
        let raw = try run(CCOperation(kCCDecrypt), input, key: key, options: CCOptions(kCCOptionECBMode),
                          capacity: input.count + blockSize)
        guard let last = raw.last, last >= 1, last <= UInt8(blockSize), Int(last) <= raw.count else {
            throw TuyaLocalDecodeError(reason: "ecb padding")
        }
        return Array(raw.dropLast(Int(last)))
    }

    private static func run(_ operation: CCOperation, _ input: [UInt8], key: [UInt8],
                            options: CCOptions, capacity: Int) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: capacity)
        var produced = 0
        let status = CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), options,
                             key, key.count, nil, input, input.count,
                             &output, capacity, &produced)
        guard status == kCCSuccess else { throw TuyaLocalDecodeError(reason: "ecb") }
        return Array(output[0..<produced])
    }

    // MARK: - AES-GCM (3.5 frames and session key)

    /// Returns ciphertext || tag (the IV is not included).
    static func gcmSeal(_ plaintext: [UInt8], key: [UInt8], iv: [UInt8], aad: [UInt8]) throws -> [UInt8] {
        guard key.count == blockSize, iv.count == gcmIVSize else {
            throw TuyaLocalDecodeError(reason: "gcm input")
        }
        do {
            let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key),
                                       nonce: AES.GCM.Nonce(data: iv), authenticating: aad)
            return Array(box.ciphertext) + Array(box.tag)
        } catch {
            throw TuyaLocalDecodeError(reason: "gcm seal")
        }
    }

    /// Verifies the tag over `aad` and returns the plaintext.
    static func gcmOpen(_ ciphertext: [UInt8], tag: [UInt8], key: [UInt8], iv: [UInt8],
                        aad: [UInt8]) throws -> [UInt8] {
        guard key.count == blockSize, iv.count == gcmIVSize, tag.count == gcmTagSize else {
            throw TuyaLocalDecodeError(reason: "gcm input")
        }
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: ciphertext, tag: tag)
            return Array(try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad))
        } catch {
            throw TuyaLocalDecodeError(reason: "gcm authentication failed")
        }
    }

    // MARK: - HMAC-SHA256

    static func hmac(_ message: [UInt8], key: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key)))
    }

    /// Length-checked comparison of two MACs without an early exit.
    static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(lhs, rhs) { difference |= left ^ right }
        return difference == 0
    }
}
