import CryptoKit
import Foundation

/// Request signing and form encoding, ported from appapi.py (_sign,
/// _mobile_hash) and requests' urlencode.
enum TuyaSigning {
    static func md5Hex(_ text: String) -> String {
        hex(Array(Insecure.MD5.hash(data: Data(text.utf8))))
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { byte in
            let digits = String(byte, radix: 16)
            return digits.count == 1 ? "0" + digits : digits
        }.joined()
    }

    /// md5 of the text with its four 8-char blocks swizzled 1,0,3,2.
    static func mobileHash(_ text: String) -> String {
        let prehash = Array(md5Hex(text))
        func block(_ start: Int) -> String { String(prehash[start..<start + 8]) }
        return block(8) + block(0) + block(24) + block(16)
    }

    /// HMAC-SHA256 over key-sorted "k=v" pairs joined by "||"; "gid" is
    /// skipped and the postData value is mobile-hashed.
    static func sign(_ pairs: [(String, String)], secret: String) -> String {
        let sorted = pairs.sorted { Array($0.0.utf8).lexicographicallyPrecedes(Array($1.0.utf8)) }
        var parts: [String] = []
        for (key, value) in sorted where key != skippedKey {
            parts.append(key + "=" + (key == postDataKey ? mobileHash(value) : value))
        }
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(parts.joined(separator: "||").utf8), using: key)
        return hex(Array(mac))
    }

    static let postDataKey = "postData"
    private static let skippedKey = "gid"

    /// application/x-www-form-urlencoded exactly like Python's urlencode:
    /// every UTF-8 byte outside [A-Za-z0-9_.-~] is percent-escaped, a space
    /// becomes "+".
    static func formEncode(_ pairs: [(String, String)]) -> String {
        pairs.map { escape($0.0) + "=" + escape($0.1) }.joined(separator: "&")
    }

    private static func escape(_ text: String) -> String {
        var output = ""
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "_"), UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: "~"):
                output.unicodeScalars.append(Unicode.Scalar(byte))
            case UInt8(ascii: " "):
                output += "+"
            default:
                output += "%" + (byte < 16 ? "0" : "") + String(byte, radix: 16, uppercase: true)
            }
        }
        return output
    }
}
