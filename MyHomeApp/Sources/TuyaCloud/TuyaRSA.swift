import Foundation
import Security

/// Plain (no padding) RSA, as appapi.py _plain_rsa_encrypt and _enc_password:
/// message^exponent mod modulus written big-endian, left-padded to 256 bytes,
/// then hex-encoded. The cipher itself is Apple's (Security, `.rsaEncryptionRaw`),
/// so the app ships no encryption of its own; this file only parses the
/// server's decimal key and wraps it as a PKCS#1 public key.
enum TuyaRSA {
    static let outputLength = 256

    /// md5-hex of the password, plain-RSA encrypted, as lowercase hex.
    static func encryptPassword(modulus: String, exponent: String, password: String) throws -> String {
        let hash = TuyaSigning.md5Hex(password)
        let output = try plainEncrypt(modulus: modulus, exponent: exponent, message: Array(hash.utf8))
        return TuyaSigning.hex(output)
    }

    static func plainEncrypt(modulus: String, exponent: String, message: [UInt8]) throws -> [UInt8] {
        guard let mod = bigEndianBytes(decimal: modulus), let exp = bigEndianBytes(decimal: exponent),
              mod.count > 1 || mod[0] > 1, mod.count <= outputLength else {
            throw TuyaCloudError.badResponse()
        }
        // Raw RSA takes exactly one modulus-sized block, numerically below the modulus.
        let body = Array(message.drop { $0 == 0 })
        let block = [UInt8](repeating: 0, count: max(mod.count - body.count, 0)) + body
        guard block.count == mod.count, block.lexicographicallyPrecedes(mod) else { throw TuyaCloudError.badResponse() }
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(Data(pkcs1PublicKey(modulus: mod, exponent: exp)) as CFData,
                                             attributes as CFDictionary, &error),
              let cipher = SecKeyCreateEncryptedData(key, .rsaEncryptionRaw, Data(block) as CFData, &error) as Data? else {
            throw TuyaCloudError.badResponse()
        }
        let bytes = Array(cipher.drop { $0 == 0 })
        guard bytes.count <= outputLength else { throw TuyaCloudError.badResponse() }
        return [UInt8](repeating: 0, count: outputLength - bytes.count) + bytes
    }

    // MARK: - Key encoding

    /// A plain decimal as minimal big-endian bytes ([0] for zero); nil when not plain decimal.
    static func bigEndianBytes(decimal text: String) -> [UInt8]? {
        guard !text.isEmpty else { return nil }
        var value: [UInt8] = [0]
        for scalar in text.unicodeScalars {
            guard scalar.value >= 0x30 && scalar.value <= 0x39 else { return nil }
            var carry = Int(scalar.value - 0x30)
            for index in stride(from: value.count - 1, through: 0, by: -1) {
                let total = Int(value[index]) * 10 + carry
                value[index] = UInt8(total & 0xFF)
                carry = total >> 8
            }
            while carry > 0 {
                value.insert(UInt8(carry & 0xFF), at: 0)
                carry >>= 8
            }
        }
        let trimmed = Array(value.drop { $0 == 0 })
        return trimmed.isEmpty ? [0] : trimmed
    }

    /// DER `RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER }`.
    static func pkcs1PublicKey(modulus: [UInt8], exponent: [UInt8]) -> [UInt8] {
        let body = derInteger(modulus) + derInteger(exponent)
        return [0x30] + derLength(body.count) + body
    }

    private static func derInteger(_ bytes: [UInt8]) -> [UInt8] {
        // A leading 0x00 keeps a high first bit from reading as negative.
        let content = (bytes.first ?? 0) & 0x80 != 0 ? [0] + bytes : bytes
        return [0x02] + derLength(content.count) + content
    }

    private static func derLength(_ length: Int) -> [UInt8] {
        guard length >= 0x80 else { return [UInt8(length)] }
        var octets: [UInt8] = []
        var rest = length
        while rest > 0 {
            octets.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        }
        return [0x80 | UInt8(octets.count)] + octets
    }
}
