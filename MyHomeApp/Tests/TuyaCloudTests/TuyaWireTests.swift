import Foundation
import XCTest
@testable import TuyaCloud

/// Request construction, signing and RSA against vectors from appapi.py.
final class TuyaWireTests: XCTestCase {
    func testMobileHashMatchesPython() {
        for vector in Vectors.document["mobileHash"].items {
            XCTAssertEqual(TuyaSigning.mobileHash(vector["input"].text), vector["hash"].text)
        }
    }

    func testSignMatchesPythonAndSkipsGid() {
        for vector in Vectors.document["sign"].items {
            let pairs = vector["pairs"].items.map { ($0.items[0].text, $0.items[1].text) }
            XCTAssertEqual(TuyaSigning.sign(pairs, secret: Vectors.config.secret), vector["sign"].text)
        }
        let base = [("a", "x"), ("time", "1")]
        XCTAssertEqual(TuyaSigning.sign(base + [("gid", "5")], secret: "k"),
                       TuyaSigning.sign(base, secret: "k"))
    }

    func testRSAMatchesPythonAndPadsTo256Bytes() throws {
        for vector in Vectors.document["rsa"].items {
            let output: String
            if let message = vector["message"].stringValue {
                let bytes = stride(from: 0, to: message.count, by: 2).map { offset -> UInt8 in
                    let start = message.index(message.startIndex, offsetBy: offset)
                    return UInt8(message[start..<message.index(start, offsetBy: 2)], radix: 16)!
                }
                output = TuyaSigning.hex(try TuyaRSA.plainEncrypt(
                    modulus: vector["modulus"].text, exponent: vector["exponent"].text, message: bytes))
            } else {
                output = try TuyaRSA.encryptPassword(
                    modulus: vector["modulus"].text, exponent: vector["exponent"].text,
                    password: vector["password"].text)
            }
            XCTAssertEqual(output, vector["hex"].text, vector["name"].text)
            XCTAssertEqual(output.count, 512, "output must be 256 bytes")
        }
    }

    func testRSARejectsGarbageModulus() {
        XCTAssertThrowsError(try TuyaRSA.encryptPassword(modulus: "12x", exponent: "65537", password: "p"))
        XCTAssertThrowsError(try TuyaRSA.encryptPassword(modulus: "1", exponent: "65537", password: "p"))
    }

    func testRequestsMatchPythonPreparedRequests() throws {
        let builder = try TuyaRequestBuilder(config: Vectors.config)
        for vector in Vectors.document["requests"].items {
            let extra = vector["extra"].items.map { ($0.items[0].text, $0.items[1]) }
            let payload: TuyaJSON? = vector["payload"].isNull ? nil : vector["payload"]
            let call = TuyaCall(
                vector["action"].text, version: vector["version"].text, payload: payload,
                extraParams: extra, requiresSession: vector["requiresSid"].boolValue ?? true)
            let request = try builder.build(call, sid: vector["sid"].text, now: Vectors.fixedTime)
            let expected = vector["expected"]
            let name = vector["name"].text
            XCTAssertEqual(request.url?.absoluteString, expected["url"].text, name)
            XCTAssertEqual(request.httpBody.map { String(decoding: $0, as: UTF8.self) },
                           expected["body"].stringValue, name)
            XCTAssertEqual(request.httpMethod, "POST", name)
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), expected["userAgent"].text, name)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"),
                           expected["contentType"].stringValue, name)
            XCTAssertEqual(request.timeoutInterval, TimeInterval(expected["timeout"].intValue ?? -1), name)
        }
    }

    func testMissingSessionIsASessionError() throws {
        let builder = try TuyaRequestBuilder(config: Vectors.config)
        XCTAssertThrowsError(try builder.build(
            TuyaCall("x", version: "1.0"), sid: nil, now: 0)) { error in
            XCTAssertEqual((error as? TuyaCloudError)?.code, "NO_SESSION")
            XCTAssertEqual((error as? TuyaCloudError)?.isSession, true)
        }
    }

    func testCompactJSONMatchesPythonDumps() throws {
        let parsed = try TuyaJSON.parse("{\"b\":[1,2.5,true,null,\"\\u00e9\\ud83d\\ude00/\"],\"a\":{}}")
        XCTAssertEqual(parsed.compactString(), "{\"b\":[1,2.5,true,null,\"\\u00e9\\ud83d\\ude00/\"],\"a\":{}}")
        XCTAssertEqual(TuyaJSON.string("\u{7f}\u{1}\"\\").compactString(), "\"\\u007f\\u0001\\\"\\\\\"")
        XCTAssertThrowsError(try TuyaJSON.parse("{\"a\":1,}"))
        XCTAssertThrowsError(try TuyaJSON.parse("[1] x"))
    }
}
