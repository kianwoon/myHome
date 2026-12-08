import XCTest
@testable import TuyaLocal

final class TuyaLocalValueTests: XCTestCase {
    func testParseKeepsOrderAndTypes() throws {
        let value = try TuyaLocalValue.parse(Array(#"{"b":true,"a":1,"c":1.5,"d":"x","e":null,"f":[1,"y"]}"#.utf8))
        let object = try XCTUnwrap(value.objectValue)
        XCTAssertEqual(object.keys, ["b", "a", "c", "d", "e", "f"])
        XCTAssertEqual(object["b"], .bool(true))
        XCTAssertEqual(object["a"], .int(1))
        XCTAssertNotEqual(object["b"], object["a"], "true is not 1")
        XCTAssertEqual(object["c"], .double(1.5))
        XCTAssertEqual(object["e"], .null)
        XCTAssertEqual(object["f"], .array([.int(1), .string("y")]))
    }

    func testParseRejectsMalformedAndTrailingText() {
        for text in ["", "{", #"{"a":}"#, "[1,]", "tru", #"{"a":1} x"#, "json obj data unvalid"] {
            XCTAssertThrowsError(try TuyaLocalValue.parse(Array(text.utf8)), text)
        }
    }

    func testCompactStringMatchesPythonJsonDumps() {
        let object = TuyaLocalObject([("k", .string("a\"b\\c\n\u{e9}\u{1f600}")), ("n", .int(-3)), ("f", .double(0.5)), ("z", .null)])
        XCTAssertEqual(TuyaLocalValue.object(object).compactString(),
                       "{\"k\":\"a\\\"b\\\\c\\n" + "\\u" + "00e9" + "\\u" + "d83d" + "\\u" + "de00" + "\",\"n\":-3,\"f\":0.5,\"z\":null}")
    }

    func testRoundTripThroughParser() throws {
        let text = #"{"protocol":4,"t":1700000000,"data":{"dps":{"1":true,"2":"a b"}}}"#
        let value = try TuyaLocalValue.parse(Array(text.utf8))
        XCTAssertEqual(value.compactString(), text)
    }

    func testDecodeReplyCopiesNestedDps() throws {
        let nested = Array(#"{"protocol":4,"data":{"dps":{"1":true}}}"#.utf8)
        let reply = try TuyaLocalPayloads.decodeReply(nested, version: .v35)
        XCTAssertEqual(reply["dps"]?.objectValue?["1"], .bool(true))
        let header = Array("3.5".utf8) + [UInt8](repeating: 0, count: 12) + Array(#"{"dps":{"2":3}}"#.utf8)
        XCTAssertEqual(try TuyaLocalPayloads.decodeReply(header, version: .v35)["dps"]?.objectValue?["2"], .int(3))
        XCTAssertThrowsError(try TuyaLocalPayloads.decodeReply(Array("nope".utf8), version: .v35))
        XCTAssertThrowsError(try TuyaLocalPayloads.decodeReply(Array("[1]".utf8), version: .v35))
    }
}
