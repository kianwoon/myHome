import XCTest
@testable import BriturnLAN

/// Real sockets on 127.0.0.1 against a fake bulb and a fake discovery responder.
/// Nothing here reaches a real LAN or device.
final class BriturnLoopbackTests: XCTestCase {
    private let host = "127.0.0.1"
    private var frames: JSON { Vectors.section("frames") }

    private func serve(_ bulb: FakeBulb, frame name: String) {
        bulb.serve(state: (frames[name] as? String).map(bytes(hex:)))
    }

    private func call(_ request: JSON, _ client: BriturnLANClient) async throws -> BriturnSetResult {
        let rgb: (r: Int, g: Int, b: Int)?
        if request["r"] != nil || request["g"] != nil || request["b"] != nil {
            rgb = (request["r"] as? Int ?? 0, request["g"] as? Int ?? 0, request["b"] as? Int ?? 0)
        } else {
            rgb = nil
        }
        return try await client.set(ip: host, on: request["on"] as? Bool, rgb: rgb,
                                    cct: number(request["cct"]), brightness: number(request["brightness"]),
                                    white: request["w"] as? Int)
    }

    func testDiscoveryParsesRepliesAndSendsProbe() async throws {
        let responder = FakeDiscoveryResponder(replies: [
            "127.0.0.1,AABBCC001122,AK001-ZJ2002", "garbage", "127.0.0.2,AA:BB:CC:00:11:33,HF-LPB100",
            "127.0.0.9,aabbcc001122,AK001-ZJ2002"])
        let client = BriturnLANClient(config: testConfig(tcpPort: 1, discoveryPort: responder.port, probe: "TEST-PROBE"))
        let found = await client.discover()
        XCTAssertEqual(found.map(\.id), ["briturn-aabbcc001122", "briturn-aabbcc001133"])
        // Repeats carry a stale ip: the last reply per id wins.
        XCTAssertEqual(found.first?.ip, "127.0.0.9")
        XCTAssertEqual(found.last?.mac, "aabbcc001133")
        XCTAssertEqual(found.last?.version, "HF-LPB100")
        let probes = responder.receivedProbes
        XCTAssertGreaterThanOrEqual(probes.count, 2, "the probe is re-sent inside the window")
        XCTAssertTrue(probes.allSatisfy { $0 == Array("TEST-PROBE".utf8) })
    }

    func testSetRoundTripReturnsParsedState() async throws {
        let bulb = FakeBulb()
        serve(bulb, frame: "fw10_colour")
        let client = BriturnLANClient(config: testConfig(tcpPort: bulb.port))
        let result = try await client.set(ip: host, on: true, rgb: (255, 0, 0))
        XCTAssertEqual(result.packets, 2)
        XCTAssertEqual(result.status?.firmware, 10)
        XCTAssertEqual(result.status?.on, true)
        XCTAssertEqual([result.status?.r, result.status?.g, result.status?.b], [200, 100, 50])
        let writes = bulb.writes(count: 2).map(hex)
        XCTAssertEqual(writes, [hex(BriturnPackets.power(on: true, firmware: 10)),
                                hex(BriturnPackets.hsv(r: 255, g: 0, b: 0, pct: nil, firmware: 10))])
        let state = try await client.state(ip: host)
        XCTAssertEqual(state, result.status)
    }

    func testStateErrors() async {
        let bulb = FakeBulb()
        bulb.serve(state: nil)
        let client = BriturnLANClient(config: testConfig(tcpPort: bulb.port))
        do {
            _ = try await client.state(ip: host)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? BriturnLANError)?.message, "no or short reply from device")
        }
        do {
            _ = try await client.set(ip: host)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? BriturnLANError)?.message,
                           "nothing to set: pass 'on', r/g/b, cct and/or brightness")
        }
    }

    /// Every bridge `handle_briturnset` scenario: same packets on the wire, same readback.
    func testSetScenariosMatchBridge() async throws {
        let bulb = FakeBulb()
        let scenarios = Vectors.list("set")
        XCTAssertGreaterThanOrEqual(scenarios.count, 100)
        for v in scenarios {
            let name = "\(v["frame"]!) \(v["request"]!)"
            serve(bulb, frame: v["frame"] as! String)
            let client = BriturnLANClient(config: testConfig(tcpPort: bulb.port))
            let expected = (v["packets"] as! [String])
            if v["ok"] as! Bool {
                let result = try await call(v["request"] as! JSON, client)
                XCTAssertEqual(result.packets, expected.count, name)
                XCTAssertEqual(bulb.writes(count: expected.count).map(hex), expected, name)
                if let s = v["status"] as? JSON {
                    XCTAssertEqual(result.status?.on, s["on"] as? Bool, name)
                    XCTAssertEqual(result.status?.firmware, s["firmware"] as? Int, name)
                    XCTAssertEqual([result.status?.r, result.status?.g, result.status?.b],
                                   [s["r"] as? Int, s["g"] as? Int, s["b"] as? Int], name)
                } else {
                    XCTAssertNil(result.status, name)
                    XCTAssertEqual(result.statusError, v["statusError"] as? String, name)
                }
            } else {
                do {
                    _ = try await call(v["request"] as! JSON, client)
                    XCTFail("expected an error for \(name)")
                } catch {
                    XCTAssertEqual((error as? BriturnLANError)?.message, v["error"] as? String, name)
                }
                XCTAssertEqual(bulb.writes(count: expected.count).map(hex), expected, name)
            }
        }
    }

    /// Every bridge `handle_briturnsetgroup` scenario: per-member success and packets.
    func testGroupScenariosMatchBridge() async throws {
        let bulb = FakeBulb()
        let members = [BriturnGroupMember(id: "briturn-aabbcc001122", ip: host),
                       BriturnGroupMember(id: "briturn-aabbcc003344", ip: host)]
        let scenarios = Vectors.list("group")
        XCTAssertGreaterThanOrEqual(scenarios.count, 100)
        for v in scenarios {
            let name = "\(v["frame"]!) \(v["request"]!)"
            serve(bulb, frame: v["frame"] as! String)
            let client = BriturnLANClient(config: testConfig(tcpPort: bulb.port))
            let request = v["request"] as! JSON
            let rgb: (r: Int, g: Int, b: Int)? = request["r"] == nil && request["g"] == nil && request["b"] == nil
                ? nil : (request["r"] as? Int ?? 0, request["g"] as? Int ?? 0, request["b"] as? Int ?? 0)
            func run() async throws -> [String: Bool] {
                try await client.setGroup(members: members, on: request["on"] as? Bool, rgb: rgb,
                                          cct: number(request["cct"]), brightness: number(request["brightness"]),
                                          white: request["w"] as? Int)
            }
            guard v["ok"] as! Bool else {
                do {
                    _ = try await run()
                    XCTFail("expected an error for \(name)")
                } catch {
                    XCTAssertEqual((error as? BriturnLANError)?.message, v["error"] as? String, name)
                }
                continue
            }
            let results = try await run()
            XCTAssertEqual(results, v["results"] as? [String: Bool], name)
            let expected = (v["packets"] as! [String: [String]]).values.flatMap { $0 }.sorted()
            XCTAssertEqual(bulb.writes(count: expected.count).map(hex).sorted(), expected, name)
        }
    }

    func testFanOutRetriesFailuresOnceAndReportsPerMember() async {
        let client = BriturnLANClient(config: testConfig(tcpPort: 1))
        let members = (1...8).map { BriturnGroupMember(id: "m\($0)", ip: host) }
        let attempts = Counter()
        let results = await client.fanOut(members: members, retryFailed: true) { member in
            let n = await attempts.bump(member.id)
            return member.id != "m3" && (member.id != "m5" || n > 1)
        }
        XCTAssertEqual(results.filter { $0.value }.count, 7)
        XCTAssertEqual(results["m3"], false)
        XCTAssertEqual(results["m5"], true)
        let seen = await attempts.counts
        XCTAssertEqual(seen["m3"], 2)
        XCTAssertEqual(seen["m1"], 1)
    }

    // MARK: Timers

    func testTimersReadMatchesBridge() async throws {
        let bulb = FakeBulb()
        for v in Vectors.list("timerReads") {
            let firmware = v["firmware"] as! Int
            let reply = bytes(hex: v["reply"] as! String)
            bulb.serve(state: bytes(hex: frames[firmware >= 10 ? "fw10_colour" : "fw5_colour"] as! String),
                       e0: firmware >= 10 ? reply : nil, legacy: firmware >= 10 ? nil : reply)
            let client = BriturnLANClient(config: testConfig(tcpPort: bulb.port))
            let result = try await client.timers(ip: host)
            let expected = v["result"] as! JSON
            XCTAssertEqual(result.timers, (expected["timers"] as! [JSON]).map(slot), "\(v["name"]!)")
            XCTAssertEqual(result.format, firmware >= 10 ? .e0 : .legacy)
            XCTAssertEqual(result.readonly, expected["readonly"] as? Bool ?? false, "\(v["name"]!)")
        }
    }

    func testSetTimersE0WritesBridgeFramesAndReadsBack() async throws {
        let bulb = FakeBulb()
        let table = bytes(hex: Vectors.section("e0Tables")["all_empty"] as! String)
        for v in Vectors.section("e0")["writes"] as! [JSON] {
            bulb.serve(state: bytes(hex: frames["fw10_colour"] as! String), e0: table)
            let client = BriturnLANClient(config: testConfig(tcpPort: bulb.port))
            let read = try await client.timers(ip: host)
            let result = try await client.setTimers(ip: host, (v["entries"] as! [JSON]).map(entry), replacing: read.handles)
            XCTAssertEqual(result.format, .e0)
            XCTAssertEqual(hex(bulb.writes(count: 1).flatMap { $0 }), v["hex"] as? String)
        }
    }

    func testSetTimersRefusesToOverwriteSceneSlots() async throws {
        let bulb = FakeBulb()
        let mixed = bytes(hex: Vectors.section("e0Tables")["mixed"] as! String)
        bulb.serve(state: bytes(hex: frames["fw10_colour"] as! String), e0: mixed)
        let client = BriturnLANClient(config: testConfig(tcpPort: bulb.port))
        let read = try await client.timers(ip: host)
        do {
            _ = try await client.setTimers(ip: host, [BriturnTimerEntry(time: "07:00", days: ["mon"], action: "on")],
                                           replacing: read.handles)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? BriturnLANError)?.message,
                           "this light has a scene/colour or paused schedule; edit it in the Briturn app")
        }
        XCTAssertTrue(bulb.writes(count: 0).isEmpty)
    }

    func testSetTimersRefusesALightChangedSinceItWasRead() async throws {
        let bulb = FakeBulb()
        let tables = Vectors.section("e0Tables"), state = bytes(hex: frames["fw10_colour"] as! String)
        bulb.serve(state: state, e0: bytes(hex: tables["all_empty"] as! String))
        let client = BriturnLANClient(config: testConfig(tcpPort: bulb.port))
        let read = try await client.timers(ip: host)
        bulb.serve(state: state, e0: bytes(hex: tables["mixed"] as! String))
        for handles in [read.handles, []] {
            do {
                _ = try await client.setTimers(ip: host, [BriturnTimerEntry(time: "07:00", days: ["mon"], action: "on")],
                                               replacing: handles)
                XCTFail("expected an error")
            } catch {
                XCTAssertTrue((error as? BriturnLANError)?.message.contains("have changed since") == true)
            }
        }
        XCTAssertTrue(bulb.writes(count: 0).isEmpty)
    }

    /// Two of the six slots arrived and the save was reported as failed: saving again must finish it.
    func testSetTimersFinishesItsOwnHalfWrittenSave() async throws {
        let bulb = FakeBulb(), state = bytes(hex: frames["fw10_colour"] as! String)
        let entries = ["07:00", "08:00", "09:00"].map { BriturnTimerEntry(time: $0, days: ["mon"], action: "on") }
        let bodies = try BriturnTimers.e0WriteFrames(entries).map { Array($0.dropFirst(BriturnWire.e0Set.count)) }
        let empty = bytes(hex: Vectors.section("e0Tables")["all_empty"] as! String)
        let none = try BriturnTimers.e0WriteFrames([]).map { Array($0.dropFirst(BriturnWire.e0Set.count)) }
        bulb.serve(state: state, e0: empty)
        let client = BriturnLANClient(config: testConfig(tcpPort: bulb.port))
        let read = try await client.timers(ip: host)
        XCTAssertEqual(read.handles, none.map(hex))
        bulb.serve(state: state, e0: Array(empty.prefix(BriturnWire.e0TableHead)) + (bodies.prefix(2) + none.dropFirst(2)).flatMap { $0 })
        _ = try await client.setTimers(ip: host, entries, replacing: read.handles)
        XCTAssertEqual(bulb.writes(count: 1).flatMap { $0 }, try BriturnTimers.e0WriteFrames(entries).flatMap { $0 })
    }

    func testSetTimersLegacyWritesBridgePackets() async throws {
        let bulb = FakeBulb()
        let legacy = Vectors.list("timerReads").first { $0["name"] as? String == "legacy" }!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 5, second: 9))!
        for v in Vectors.section("legacy")["writes"] as! [JSON] {
            bulb.serve(state: bytes(hex: frames["fw5_colour"] as! String), legacy: bytes(hex: legacy["reply"] as! String))
            let client = BriturnLANClient(config: testConfig(tcpPort: bulb.port))
            let result = try await client.setTimers(ip: host, (v["entries"] as! [JSON]).map(entry), replacing: [], now: now, calendar: calendar)
            XCTAssertEqual(result.format, .legacy)
            XCTAssertEqual(bulb.writes(count: 2).map(hex), v["packets"] as? [String])
        }
    }

    func testSetTimersRejectsMoreThanSixEntries() async {
        let client = BriturnLANClient(config: testConfig(tcpPort: 1))
        do {
            _ = try await client.setTimers(ip: host, Array(repeating: BriturnTimerEntry(), count: 7), replacing: [])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? BriturnLANError)?.message, "timers must be a list of at most 6 entries")
        }
    }
}

private actor Counter {
    private(set) var counts: [String: Int] = [:]
    func bump(_ key: String) -> Int {
        counts[key, default: 0] += 1
        return counts[key]!
    }
}
