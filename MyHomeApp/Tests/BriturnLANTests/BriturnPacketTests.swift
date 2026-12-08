import XCTest
@testable import BriturnLAN

/// Byte-for-byte parity with bridge.py's builders and parsers (vectors.json).
final class BriturnPacketTests: XCTestCase {
    private var builders: JSON { Vectors.section("builders") }

    private func list(_ key: String) -> [JSON] { builders[key] as! [JSON] }

    func testChecksum() {
        for v in list("checksum") {
            XCTAssertEqual(hex([BriturnPackets.checksum(bytes(hex: v["input"] as! String))]), v["out"] as? String)
        }
    }

    func testPower() {
        for v in list("power") {
            let packet = BriturnPackets.power(on: v["on"] as! Bool, firmware: v["fw"] as! Int)
            XCTAssertEqual(hex(packet), v["hex"] as? String, "\(v)")
        }
    }

    func testHSVAndLegacyColour() {
        let vectors = list("hsv")
        XCTAssertGreaterThan(vectors.count, 100)
        for v in vectors {
            let packet = BriturnPackets.hsv(r: v["r"] as! Int, g: v["g"] as! Int, b: v["b"] as! Int,
                                            pct: number(v["pct"]), firmware: v["fw"] as! Int)
            XCTAssertEqual(hex(packet), v["hex"] as? String, "\(v)")
        }
    }

    func testBrightness() {
        for v in list("brightness") {
            XCTAssertEqual(hex(BriturnPackets.brightness(pct: number(v["pct"])!)), v["hex"] as? String, "\(v)")
        }
    }

    func testCCT() {
        for v in list("cct") {
            let packet = BriturnPackets.cct(BriturnPackets.truncated(number(v["cct"])!),
                                            brightness: BriturnPackets.truncated(number(v["bright"])!))
            XCTAssertEqual(hex(packet), v["hex"] as? String, "\(v)")
        }
    }

    func testSetTime() {
        for v in list("time") {
            let packet = BriturnPackets.setTime(
                year: v["year"] as! Int, month: v["month"] as! Int, day: v["day"] as! Int,
                hour: v["hour"] as! Int, minute: v["minute"] as! Int, second: v["second"] as! Int,
                weekdayFromMonday: v["wday"] as! Int)
            XCTAssertEqual(hex(packet), v["hex"] as? String, "\(v)")
        }
    }

    func testTimePacketFromCalendar() throws {
        // 2026-12-08 14:05:09 is a Tuesday (tm_wday 1): the first, second and last vectors share it.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 5, second: 9))!
        let expected = try XCTUnwrap(builders["time"] as? [JSON]).first { $0["wday"] as? Int == 1 }!
        XCTAssertEqual(hex(BriturnLANClient.timePacket(now: now, calendar: calendar)), expected["hex"] as? String)
    }

    func testDiscoveryReplies() {
        var parsed = 0
        for v in Vectors.list("discovery") {
            if let mac = v["mac"] as? String {
                XCTAssertEqual(BriturnPackets.normalizeMAC(mac), v["normalized"] as? String)
                continue
            }
            let reply = BriturnPackets.parseDiscoveryReply(bytes(hex: v["payload"] as! String))
            if let expected = v["out"] as? JSON {
                parsed += 1
                XCTAssertEqual(reply?.id, expected["id"] as? String, "\(v)")
                XCTAssertEqual(reply?.mac, expected["mac"] as? String)
                XCTAssertEqual(reply?.ip, expected["ip"] as? String)
                XCTAssertEqual(reply?.version, expected["version"] as? String)
            } else {
                XCTAssertNil(reply, "\(v)")
            }
        }
        XCTAssertGreaterThanOrEqual(parsed, 3)
    }

    func testStatusReplies() {
        for v in Vectors.list("status") {
            let reply = (v["reply"] as? String).map(bytes(hex:))
            if v["ok"] as! Bool {
                let s = v["status"] as! JSON
                let status = try? BriturnPackets.parseStatus(reply: reply)
                XCTAssertEqual(status?.on, s["on"] as? Bool, "\(v["name"]!)")
                XCTAssertEqual(status?.rawPower, s["raw_power"] as? Int)
                XCTAssertEqual(status?.mode, s["mode"] as? Int)
                XCTAssertEqual(status?.w, s["w"] as? Int)
                XCTAssertEqual(status?.cool, s["cool"] as? Int)
                XCTAssertEqual(status?.firmware, s["firmware"] as? Int)
                XCTAssertEqual([status?.r, status?.g, status?.b], [s["r"] as? Int, s["g"] as? Int, s["b"] as? Int])
            } else {
                XCTAssertThrowsError(try BriturnPackets.parseStatus(reply: reply)) {
                    XCTAssertEqual(($0 as? BriturnLANError)?.message, v["error"] as? String, "\(v["name"]!)")
                }
            }
            let colour = reply.flatMap(BriturnPackets.stateFrame(in:)).map(BriturnPackets.colourState(frame:))
            let expected = v["colourState"] as? [Int]
            // The bridge's read treats an empty or short reply as unreadable before anchoring.
            XCTAssertEqual(colour.map { [$0.r, $0.g, $0.b, $0.cct] }, expected, "\(v["name"]!)")
        }
    }

    func testE0Parse() {
        for v in Vectors.section("e0")["parse"] as! [JSON] {
            let slots = BriturnTimers.parseE0(bytes(hex: v["buf"] as! String))
            let expected = (v["slots"] as? [JSON])?.map(slot)
            XCTAssertEqual(slots, expected, "\(v["name"]!)")
        }
    }

    func testE0SlotFrames() {
        let vectors = Vectors.section("e0")["frames"] as! [JSON]
        XCTAssertGreaterThan(vectors.count, 20)
        for v in vectors {
            let item = entry(v["entry"] as! JSON)
            let index = v["index"] as! Int
            if let expected = v["hex"] as? String {
                XCTAssertEqual(hex(try BriturnTimers.e0SlotFrame(index: index, entry: item)), expected, "\(v)")
            } else {
                XCTAssertThrowsError(try BriturnTimers.e0SlotFrame(index: index, entry: item)) {
                    XCTAssertEqual(($0 as? BriturnLANError)?.message, v["error"] as? String)
                }
            }
        }
    }

    func testE0WriteFrames() throws {
        for v in Vectors.section("e0")["writes"] as! [JSON] {
            let entries = (v["entries"] as! [JSON]).map(entry)
            let frames = try BriturnTimers.e0WriteFrames(entries)
            XCTAssertEqual(hex(frames.flatMap { $0 }), v["hex"] as? String)
        }
    }

    func testLegacySlotsAndWrite() {
        let legacy = Vectors.section("legacy")
        for v in legacy["slots"] as! [JSON] {
            XCTAssertEqual(hex(BriturnTimers.legacySlot(entry(v["entry"] as! JSON))), v["hex"] as? String, "\(v)")
        }
        for v in legacy["writes"] as! [JSON] {
            let entries = (v["entries"] as! [JSON]).map(entry)
            let packets = v["packets"] as! [String]
            XCTAssertEqual(hex(BriturnTimers.legacyWrite(entries)), packets[1])
        }
    }

    func testLegacyAndE0ReadsMatchHandler() throws {
        for v in Vectors.list("timerReads") {
            let result = v["result"] as! JSON
            let reply = bytes(hex: v["reply"] as! String)
            let expected = (result["timers"] as! [JSON]).map(slot)
            if v["firmware"] as! Int >= 10 {
                XCTAssertEqual(BriturnTimers.parseE0(reply), expected, "\(v["name"]!)")
                XCTAssertEqual(BriturnTimers.hasUnsupported(expected), result["readonly"] as? Bool)
            } else {
                XCTAssertEqual(BriturnTimers.parseLegacy(reply), expected, "\(v["name"]!)")
            }
        }
    }
}
