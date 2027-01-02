import XCTest
@testable import MyHomeCore
@testable import KEFControl

/// Scripted transport: path (from the query or the POST body) → (status, JSON).
final class FakeKEFTransport: KEFTransport, @unchecked Sendable {
    var replies: [String: (Int, String)] = [:]
    var failure: Error?
    private(set) var requests: [URLRequest] = []

    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        requests.append(request)
        if let failure { throw failure }
        var key = ""
        if let url = request.url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           let path = items.first(where: { $0.name == "path" })?.value { key = path }
        if let body = request.httpBody, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            key = "set:" + (json["path"] as? String ?? "")
        }
        let reply = replies[key] ?? (404, "")
        return (reply.0, Data(reply.1.utf8))
    }
}

/// A speaker on its way to standby: it reports standby after some status reads, and ignores a wake until then
/// and for `deafFor` seconds more.
final class SleepyKEFTransport: KEFTransport, @unchecked Sendable {
    private(set) var statusReadsLeft: Int
    private let deafFor: TimeInterval
    private var source: String
    private var targetReadsUntilAwake: Int?
    private var hearsFrom: Date?
    private(set) var awake = false
    private(set) var written: [String] = []

    init(statusReadsBeforeStandby: Int, deafFor: TimeInterval, source: String = KEFProtocol.sourceStandby, wakesAfterReads: Int? = nil) {
        statusReadsLeft = statusReadsBeforeStandby
        self.deafFor = deafFor
        self.source = source
        targetReadsUntilAwake = wakesAfterReads
    }

    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        if let body = request.httpBody, let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
           let value = (json["value"] as? [String: Any])?[KEFProtocol.typeSource] as? String {
            written.append(value)
            source = value
            if let hearsFrom, Date() >= hearsFrom { awake = true }
            return (200, Data("[]".utf8))
        }
        let path = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "path" }?.value }
        switch path {
        case KEFProtocol.physicalSource: return (200, Data(#"[{"kefPhysicalSource":"\#(source)"}]"#.utf8))
        case KEFProtocol.powerTarget:
            if let left = targetReadsUntilAwake { targetReadsUntilAwake = left - 1; awake = left <= 1 }
            return (200, Data(#"[{"powerTarget":{"target":"\#(awake ? "online" : "networkStandby")"}}]"#.utf8))
        case KEFProtocol.speakerStatus:
            statusReadsLeft -= 1
            if statusReadsLeft < 0, hearsFrom == nil { hearsFrom = Date().addingTimeInterval(deafFor) }
            return (200, Data(#"[{"kefSpeakerStatus":"\#(statusReadsLeft < 0 ? "standby" : "powerOn")"}]"#.utf8))
        default: return (404, Data())
        }
    }
}

final class KEFClientTests: XCTestCase {
    private let host = "192.0.2.10"

    private func makeClient(_ transport: FakeKEFTransport) throws -> KEFClient {
        try KEFClient(host: host, transport: transport, config: Self.quick)
    }

    /// The default settings with the waits shortened.
    private static let quick: KEFConfig = {
        var config = KEFConfig.defaults
        config.powerSettleTimeout = 0.5; config.powerSettleInterval = 0.01; config.standbySettle = 0.02
        return config
    }()

    func testRejectsInvalidAddresses() {
        for bad in ["", "kef.local", "http://1.2.3.4", "1.2.3", "256.1.1.1", "01.2.3.4", "1.2.3.4/x", "1.2.3.4:80"] {
            XCTAssertThrowsError(try KEFClient(host: bad), bad)
        }
        XCTAssertNoThrow(try KEFClient(host: "10.0.0.5"))
    }

    func testFetchStateDecodesAllFields() async throws {
        let t = FakeKEFTransport()
        t.replies[KEFProtocol.speakerStatus] = (200, #"[{"type":"kefSpeakerStatus","kefSpeakerStatus":"poweredOn"}]"#)
        t.replies[KEFProtocol.volume] = (200, #"[{"type":"i32_","i32_":35}]"#)
        t.replies[KEFProtocol.mute] = (200, #"[{"type":"bool_","bool_":true}]"#)
        t.replies[KEFProtocol.physicalSource] = (200, #"[{"type":"kefPhysicalSource","kefPhysicalSource":"optic"}]"#)
        let state = try await makeClient(t).fetchState()
        XCTAssertEqual(state, KEFState(power: .active, volume: 35, muted: true, input: .optical, maxVolume: nil))
    }

    func testMissingFieldsStayNilAndUnknownEnumsSurvive() async throws {
        let t = FakeKEFTransport()
        t.replies[KEFProtocol.speakerStatus] = (200, #"[{"type":"kefSpeakerStatus","kefSpeakerStatus":"bogus"}]"#)
        t.replies[KEFProtocol.physicalSource] = (200, #"[{"type":"kefPhysicalSource","kefPhysicalSource":"newThing"}]"#)
        let state = try await makeClient(t).fetchState()
        XCTAssertEqual(state.power, .unknown("bogus"))
        XCTAssertEqual(state.input, .unknown("newThing"))
        XCTAssertNil(state.volume)
        XCTAssertNil(state.muted)
    }

    func testFetchStateThrowsWhenNothingReadable() async {
        let t = FakeKEFTransport()
        t.failure = URLError(.timedOut)
        do { _ = try await makeClient(t).fetchState(); XCTFail() } catch { XCTAssertEqual(error as? KEFError, .timeout) }
    }

    func testErrorMapping() async {
        let t = FakeKEFTransport()
        t.replies[KEFProtocol.volume] = (403, "")
        do { _ = try await makeClient(t).fetchState(); XCTFail() } catch { XCTAssertEqual(error as? KEFError, .authenticationRequired) }
        t.replies[KEFProtocol.volume] = (500, "")
        t.replies[KEFProtocol.speakerStatus] = (200, "not json")
        do { _ = try await makeClient(t).fetchState(); XCTFail() } catch { XCTAssertNotNil(error as? KEFError) }
        t.failure = URLError(.cannotConnectToHost)
        do { _ = try await makeClient(t).fetchState(); XCTFail() } catch { XCTAssertEqual(error as? KEFError, .unreachable) }
    }

    func testIdentityParsesMacAndReleaseText() async throws {
        let t = FakeKEFTransport()
        t.replies[KEFProtocol.releaseText] = (200, #"[{"type":"string_","string_":"LS50WII_V1.2.3"}]"#)
        t.replies[KEFProtocol.primaryMac] = (200, #"[{"type":"string_","string_":"AA:BB:CC:00:11:22"}]"#)
        let identity = try await makeClient(t).fetchIdentity()
        XCTAssertEqual(identity.macAddress, "aabbcc001122")
        XCTAssertEqual(identity.model, "LS50WII")
        XCTAssertEqual(identity.firmware, "V1.2.3")
        XCTAssertEqual(identity.deviceID, "kef:aabbcc001122")
        XCTAssertTrue(identity.isSupportedModel)
        XCTAssertFalse(KEFIdentity(model: "LSXII", firmware: "", macAddress: "aabbcc001122").isSupportedModel)
    }

    /// Shapes captured from a real LS50 Wireless II (placeholder MAC).
    func testRealDeviceShapes() async throws {
        let t = FakeKEFTransport()
        t.replies[KEFProtocol.releaseText] = (200, #"[{"string_":"LS50WII_V41192","type":"string_"}]"#)
        t.replies[KEFProtocol.modelName] = (200, #"[{"string_":"SP4025","type":"string_"}]"#)
        t.replies[KEFProtocol.firmwareVersion] = (200, #"[{"string_":"420.390.390.070.0000","type":"string_"}]"#)
        t.replies[KEFProtocol.primaryMac] = (200, #"[{"string_":"00:11:22:33:44:55","type":"string_"}]"#)
        t.replies[KEFProtocol.speakerStatus] = (200, #"[{"kefSpeakerStatus":"powerOn","type":"kefSpeakerStatus"}]"#)
        t.replies[KEFProtocol.volume] = (200, #"[{"type":"i32_","i32_":95}]"#)
        t.replies[KEFProtocol.mute] = (200, #"[{"type":"bool_","bool_":false}]"#)
        t.replies[KEFProtocol.physicalSource] = (200, #"[{"type":"kefPhysicalSource","kefPhysicalSource":"analog"}]"#)
        t.replies[KEFProtocol.maximumVolume] = (200, #"[{"type":"i32_","i32_":95}]"#)
        let client = try makeClient(t)
        let identity = try await client.fetchIdentity()
        XCTAssertEqual(identity.model, "LS50WII")
        XCTAssertEqual(identity.firmware, "420.390.390.070.0000")
        XCTAssertTrue(identity.isSupportedModel)
        XCTAssertTrue(KEFIdentity(model: "SP4025", firmware: "", macAddress: "001122334455").isSupportedModel)
        let state = try await client.fetchState()
        XCTAssertEqual(state, KEFState(power: .active, volume: 95, muted: false, input: .analog, maxVolume: 95))
    }

    func testStandbySourceOverridesLaggingStatusAndIsNotAnInput() async throws {
        let t = FakeKEFTransport()
        t.replies[KEFProtocol.speakerStatus] = (200, #"[{"kefSpeakerStatus":"powerOn","type":"kefSpeakerStatus"}]"#)
        t.replies[KEFProtocol.physicalSource] = (200, #"[{"type":"kefPhysicalSource","kefPhysicalSource":"standby"}]"#)
        var state = try await makeClient(t).fetchState()
        XCTAssertEqual(state.power, .standby)
        XCTAssertNil(state.input)
        t.replies[KEFProtocol.physicalSource] = (200, #"[{"type":"kefPhysicalSource","kefPhysicalSource":"powerOn"}]"#)
        state = try await makeClient(t).fetchState()
        XCTAssertEqual(state.power, .active)
        XCTAssertNil(state.input)
    }

    func testIdentityMalformedMacRejected() async {
        let t = FakeKEFTransport()
        t.replies[KEFProtocol.releaseText] = (200, #"[{"type":"string_","string_":"LS50WII_V1"}]"#)
        t.replies[KEFProtocol.primaryMac] = (200, #"[{"type":"string_","string_":"zz"}]"#)
        do { _ = try await makeClient(t).fetchIdentity(); XCTFail() } catch { XCTAssertEqual(error as? KEFError, .malformedResponse) }
    }

    func testWriteEncodingTypedBodies() throws {
        let client = try makeClient(FakeKEFTransport())
        func body(_ request: URLRequest) -> String { String(data: request.httpBody!, encoding: .utf8)! }
        let volume = try client.writeRequest(path: KEFProtocol.volume, type: KEFProtocol.typeInt, value: 30)
        XCTAssertEqual(volume.httpMethod, "POST")
        XCTAssertEqual(volume.url?.absoluteString, "http://192.0.2.10:80/api/setData")
        XCTAssertEqual(body(volume), #"{"path":"player:volume","roles":"value","value":{"i32_":30,"type":"i32_"}}"#)
        let mute = try client.writeRequest(path: KEFProtocol.mute, type: KEFProtocol.typeBool, value: true)
        XCTAssertTrue(body(mute).contains(#""bool_":true"#))
    }

    func testWritesSendOnceAndGuardInputs() async throws {
        let t = FakeKEFTransport()
        t.replies["set:" + KEFProtocol.volume] = (200, "[]")
        t.replies["set:" + KEFProtocol.physicalSource] = (200, "[]")
        let client = try makeClient(t)
        try await client.setVolume(30)
        try await client.setPower(true)
        XCTAssertTrue(String(data: t.requests.last!.httpBody!, encoding: .utf8)!.contains("powerOn"))
        try await client.setPower(false)
        XCTAssertTrue(String(data: t.requests.last!.httpBody!, encoding: .utf8)!.contains("standby"))
        XCTAssertEqual(writes(t), 3)
        do { try await client.setVolume(101); XCTFail() } catch { XCTAssertEqual(error as? KEFError, .volumeOutOfRange(0...100)) }
        do { try await client.setInput(.unknown("x")); XCTFail() } catch { XCTAssertEqual(error as? KEFError, .unsupportedInput("x")) }
        XCTAssertEqual(writes(t), 3, "rejected inputs never reach the wire")
        t.replies["set:" + KEFProtocol.volume] = (500, "")
        do { try await client.setVolume(10); XCTFail() } catch { XCTAssertEqual(error as? KEFError, .rejected(500)) }
    }

    private func writes(_ transport: FakeKEFTransport) -> Int { transport.requests.filter { $0.httpMethod == "POST" }.count }

    /// Real speaker, 2027-01-02: `powerOn` written while it played from AUX, or woke on it, took it off AUX.
    func testPowerOnIsSentOnlyToASpeakerThatIsNotKnownToBeOnOrWaking() async throws {
        let on = "powerOn", standby = "standby", online = "online", asleep = "networkStandby"
        let cases: [(status: String, source: String?, target: String?, writes: Int, why: String)] = [
            (on, "analog", online, 0, "playing"),
            (on, on, online, 0, "on, no input chosen"),
            (standby, "analog", online, 0, "waking on an input, whoever chose it"),
            (standby, standby, asleep, 1, "in standby"),
            (standby, "analog", asleep, 1, "asleep with an input still shown"),
            (on, "analog", nil, 1, "power target unreadable"),
            (on, nil, online, 1, "source unreadable"),
        ]
        for item in cases {
            let t = FakeKEFTransport()
            t.replies["set:" + KEFProtocol.physicalSource] = (200, "[]")
            t.replies[KEFProtocol.speakerStatus] = (200, #"[{"kefSpeakerStatus":"\#(item.status)"}]"#)
            if let source = item.source { t.replies[KEFProtocol.physicalSource] = (200, #"[{"kefPhysicalSource":"\#(source)"}]"#) }
            if let target = item.target { t.replies[KEFProtocol.powerTarget] = (200, #"[{"powerTarget":{"target":"\#(target)"}}]"#) }
            try await makeClient(t).setPower(true)
            XCTAssertEqual(writes(t), item.writes, item.why)
            try await makeClient(t).setPower(false)
            XCTAssertEqual(writes(t), item.writes + 1, "off is always sent: \(item.why)")
        }
    }

    /// Real speaker, 2027-01-02: AUX or `powerOn` written as it began to report standby was ignored.
    func testAWakeIsHeldUntilTheSpeakerHasEnteredStandby() async throws {
        for wakeWithInput in [true, false] {
            let speaker = SleepyKEFTransport(statusReadsBeforeStandby: 3, deafFor: 0.01)
            let client = try KEFClient(host: host, transport: speaker, config: Self.quick)
            if wakeWithInput { try await client.setInput(.analog) } else { try await client.setPower(true) }
            XCTAssertEqual(speaker.written, [wakeWithInput ? "analog" : "powerOn"])
            XCTAssertTrue(speaker.awake, "the wake was ignored")
        }
    }

    /// An "on" whose first look came before the speaker had taken up an input just written.
    func testPowerOnLooksAgainBeforeItWakesASpeakerShowingAnInput() async throws {
        let speaker = SleepyKEFTransport(statusReadsBeforeStandby: 0, deafFor: 0, source: "analog", wakesAfterReads: 2)
        try await KEFClient(host: host, transport: speaker, config: Self.quick).setPower(true)
        XCTAssertEqual(speaker.written, [])
    }

    /// Real speaker, 2027-01-02: a speaker that had just woken ignored an "off" and stayed on.
    func testPowerOnStopsWaitingForAStandbyThatNeverComes() async throws {
        let speaker = SleepyKEFTransport(statusReadsBeforeStandby: 1000, deafFor: 0, source: "analog", wakesAfterReads: 3)
        try await KEFClient(host: host, transport: speaker, config: Self.quick).setPower(true)
        XCTAssertEqual(speaker.written, [])
        XCTAssertEqual(speaker.statusReadsLeft, 998, "it waited on after the speaker turned out to be on")
    }

    func testAnOlderWriteThatEndsLeavesTheNewerOnePending() {
        var kef = KEFReading()
        let first = kef.begin(.power), second = kef.begin(.power)
        kef.end(.power, generation: first)
        XCTAssertEqual(kef.pending, [.power])
        kef.end(.power, generation: second)
        XCTAssertEqual(kef.pending, [])
        var cast = CastReading()
        let older = cast.begin(.volume), newer = cast.begin(.volume)
        cast.end(.volume, generation: older)
        XCTAssertEqual(cast.pending, [.volume])
        cast.end(.volume, generation: newer)
        XCTAssertEqual(cast.pending, [])
    }

    func testBackoffSchedule() {
        let c = KEFConfig.defaults
        XCTAssertEqual([0, 1, 2, 3, 4, 9].map(c.backoff(afterFailures:)), [0, 30, 60, 120, 300, 300])
    }
}
