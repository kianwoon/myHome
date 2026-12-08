import Foundation

/// Plain (no padding) RSA, ported from appapi.py _plain_rsa_encrypt and
/// _enc_password: pow(int(message), exponent, modulus) written big-endian and
/// left-padded to 256 bytes, then hex-encoded. Pure Swift so a fake modulus in
/// a test behaves exactly like the server's key.
enum TuyaRSA {
    static let outputLength = 256

    /// md5-hex of the password, plain-RSA encrypted, as lowercase hex.
    static func encryptPassword(modulus: String, exponent: String, password: String) throws -> String {
        let hash = TuyaSigning.md5Hex(password)
        let output = try plainEncrypt(modulus: modulus, exponent: exponent, message: Array(hash.utf8))
        return TuyaSigning.hex(output)
    }

    static func plainEncrypt(modulus: String, exponent: String, message: [UInt8]) throws -> [UInt8] {
        guard var mod = limbs(decimal: modulus), let exp = limbs(decimal: exponent) else {
            throw TuyaCloudError.badResponse()
        }
        trim(&mod)
        guard mod.count > 0, !(mod.count == 1 && mod[0] <= 1) else { throw TuyaCloudError.badResponse() }
        let length = mod.count
        let base = reduce(limbs(bytes: message), modulus: mod, length: length)
        var result = [UInt32](repeating: 0, count: length)
        result[0] = 1
        // Square-and-multiply, high bit first.
        for bit in bits(of: exp) {
            result = mulMod(result, result, modulus: mod)
            if bit { result = mulMod(result, base, modulus: mod) }
        }
        let bytes = toBytes(result)
        guard bytes.count <= outputLength else { throw TuyaCloudError.badResponse() }
        return [UInt8](repeating: 0, count: outputLength - bytes.count) + bytes
    }

    // MARK: - Limb arithmetic (little-endian UInt32)

    /// Decimal digits -> limbs; nil when the text is not a plain decimal.
    private static func limbs(decimal text: String) -> [UInt32]? {
        guard !text.isEmpty else { return nil }
        var value: [UInt32] = [0]
        for scalar in text.unicodeScalars {
            guard scalar.value >= 0x30 && scalar.value <= 0x39 else { return nil }
            var carry = UInt64(scalar.value - 0x30)
            for index in 0..<value.count {
                let product = UInt64(value[index]) * 10 + carry
                value[index] = UInt32(truncatingIfNeeded: product)
                carry = product >> 32
            }
            if carry > 0 { value.append(UInt32(carry)) }
        }
        return value
    }

    private static func limbs(bytes: [UInt8]) -> [UInt32] {
        var value: [UInt32] = []
        var index = bytes.count
        while index > 0 {
            var limb: UInt32 = 0
            for offset in 0..<4 where index - 1 - offset >= 0 {
                limb |= UInt32(bytes[index - 1 - offset]) << UInt32(8 * offset)
            }
            value.append(limb)
            index -= 4
        }
        return value.isEmpty ? [0] : value
    }

    private static func trim(_ value: inout [UInt32]) {
        while value.count > 1, value[value.count - 1] == 0 { value.removeLast() }
    }

    private static func toBytes(_ value: [UInt32]) -> [UInt8] {
        var bytes: [UInt8] = []
        for limb in value.reversed() {
            for shift in stride(from: 24, through: 0, by: -8) {
                bytes.append(UInt8(truncatingIfNeeded: limb >> UInt32(shift)))
            }
        }
        while bytes.count > 1, bytes[0] == 0 { bytes.removeFirst() }
        return bytes
    }

    /// Bits of a number, most significant first (no leading zeros).
    private static func bits(of value: [UInt32]) -> [Bool] {
        var result: [Bool] = []
        for limb in value.reversed() {
            for shift in stride(from: 31, through: 0, by: -1) {
                result.append((limb >> UInt32(shift)) & 1 == 1)
            }
        }
        while let first = result.first, !first { result.removeFirst() }
        return result
    }

    /// value mod modulus, padded to `length` limbs.
    private static func reduce(_ value: [UInt32], modulus: [UInt32], length: Int) -> [UInt32] {
        var result = [UInt32](repeating: 0, count: length)
        for bit in bits(of: value) {
            result = addMod(result, result, modulus: modulus)
            if bit {
                var one = [UInt32](repeating: 0, count: length)
                one[0] = 1
                result = addMod(result, one, modulus: modulus)
            }
        }
        return result
    }

    /// (a + b) mod m for a, b < m, all `m.count` limbs.
    private static func addMod(_ a: [UInt32], _ b: [UInt32], modulus: [UInt32]) -> [UInt32] {
        var sum = a
        var carry: UInt64 = 0
        for index in 0..<sum.count {
            let total = UInt64(a[index]) + UInt64(b[index]) + carry
            sum[index] = UInt32(truncatingIfNeeded: total)
            carry = total >> 32
        }
        if carry > 0 || compare(sum, modulus) >= 0 {
            var borrow: Int64 = 0
            for index in 0..<sum.count {
                var difference = Int64(sum[index]) - Int64(modulus[index]) - borrow
                if difference < 0 {
                    difference += 1 << 32
                    borrow = 1
                } else {
                    borrow = 0
                }
                sum[index] = UInt32(truncatingIfNeeded: difference)
            }
        }
        return sum
    }

    private static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        for index in stride(from: a.count - 1, through: 0, by: -1) where a[index] != b[index] {
            return a[index] < b[index] ? -1 : 1
        }
        return 0
    }

    /// (a * b) mod m by double-and-add over the bits of b.
    private static func mulMod(_ a: [UInt32], _ b: [UInt32], modulus: [UInt32]) -> [UInt32] {
        var result = [UInt32](repeating: 0, count: modulus.count)
        for bit in bits(of: b) {
            result = addMod(result, result, modulus: modulus)
            if bit { result = addMod(result, a, modulus: modulus) }
        }
        return result
    }
}
