import Foundation
import XCTest
@testable import TuyaBLE

// Fakes for the BLE activation tests: a scripted unbound device (flags 11/12), a transport that
// hands out one link per connect, a fake cloud and key store, and byte builders. All ids and keys
// are obviously fake.

enum ActivationFixture {
    static let key11 = [UInt8](repeating: 0x11, count: 16)
    static let iv = [UInt8](repeating: 0x22, count: 16)
    /// The release frame's key (`resetKey`) and IV (`random`), and the advert's product bytes.
    static let resetKey = [UInt8](repeating: 0x33, count: 16)
    static let resetRandom = [UInt8](repeating: 0x44, count: 16)
    static let productBytes: [UInt8] = [0xAB, 0xCD, 0x01, 0x0F]
    static let srand: [UInt8] = [0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6]
    static let authKey: [UInt8] = (0..<32).map { UInt8(0x40 + $0) }
    static let uuid = "fakeuuid01234567"
    static let token = "TOKENabcdef012345"
    static let devID = "vdevfake000000000001"
    static let localKey = "abcdefghijklmnop"
    static let secKey = "fakeseckey012345"
    static let productKey = "fakeproductkey01"
    static let peripheral = "peripheral-fan"

    static var config: TuyaBLEActivationConfig {
        TuyaBLEActivationConfig(findTimeoutSeconds: 1, connectTimeoutSeconds: 1, responseTimeoutSeconds: 1,
                                chunkTimeoutSeconds: 0.5, pairMarker: 1, pairTrailerHex: "", tokenStart: 2, tokenEnd: 10,
                                packetMaxSizeFloor: 20, timeZoneStyle: "offset", wifiActiveResultCode: "WIFI_ACTIVE")
    }

    /// DEVICE_INFO reply of an unbound protocol 4.8 device (90 bytes).
    static func infoPayload(flagByte: UInt8 = 0x20, isBind: UInt8 = 0, flag2: UInt8 = 0x06, oldDevID: String = "") -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 90)
        p[0] = 1; p[1] = 2; p[2] = 4; p[3] = 8; p[4] = flagByte; p[5] = isBind
        p.replaceSubrange(6..<12, with: srand)
        p[12] = 3; p[13] = 1
        p.replaceSubrange(14..<46, with: authKey)
        p[54] = flag2
        p.replaceSubrange(55..<(55 + oldDevID.utf8.count), with: Array(oldDevID.utf8))
        p.replaceSubrange(85..<88, with: [0x01, 0x02, 0x03])
        return p
    }

    /// FETCH_WIFI_INFO reply.
    static func wifiPayload(needSchema: Bool = true, packetMaxSize: Int = 60, devID: String = "") -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 89)
        p[0] = 1; p[1] = 3; p[2] = 3
        p.replaceSubrange(3..<7, with: [0x00, 0x00, 0x01, 0x02])
        p[7] = 1; p[8] = 4
        p.replaceSubrange(9..<12, with: [1, 2, 3])
        p.replaceSubrange(12..<15, with: [4, 5, 6])
        p.replaceSubrange(15..<18, with: [7, 8, 9])
        p.replaceSubrange(18..<21, with: [1, 0, 7])
        p[21] = 2; p[22] = 1; p[23] = 1; p[24] = 3
        p[25] = needSchema ? 1 : 0
        p[26] = UInt8(packetMaxSize >> 8); p[27] = UInt8(packetMaxSize & 0xFF)
        p.replaceSubrange(28..<34, with: [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
        p.replaceSubrange(34..<50, with: Array(productKey.utf8))
        p.replaceSubrange(50..<66, with: Array("fakefirmwarekey1".utf8))
        p.replaceSubrange(66..<(66 + devID.utf8.count), with: Array(devID.utf8))
        p[88] = UInt8(uuid.utf8.count)
        p += Array(uuid.utf8) + [3] + Array("udf".utf8)
        return p
    }

    static func activateResult(resultCode: String = "BLE_ACTIVE", relyCloud: Bool = false,
                               errorCode: String? = nil) -> TuyaBLEActivateResult {
        TuyaBLEActivateResult(devID: devID, localKey: localKey, secKey: secKey, resultCode: resultCode,
                              relyCloud: relyCloud, errorCode: errorCode,
                              fields: ["schema": "\"[{}]\"", "schemaId": "\"sid1\"", "capability": "5", "resetFactory": "false",
                                       "stdTimeZone": "\"+08:00\"", "timeZone": "\"+08:00\"", "dstIntervals": "[]"])
    }
}

/// Collects events from the device, the cloud and the key store in one order.
final class OrderRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

/// The device side of the activation exchange.
final class ActivationDevice: TuyaBLELink, @unchecked Sendable {
    let notifications: AsyncStream<[UInt8]>
    private let sink: AsyncStream<[UInt8]>.Continuation
    private let lock = NSLock()
    private var reassembler = TuyaBLEReassembler()
    private var keys: TuyaBLEKeys
    /// Replies are sealed with these instead (a device that holds another key).
    private var replyKeys: TuyaBLEKeys?
    private var deviceSeq: UInt32 = 100
    private(set) var received: [TuyaBLEMessage] = []
    private(set) var disconnected = false
    private let recorder: OrderRecorder

    var infoPayload: [UInt8] = ActivationFixture.infoPayload()
    var pairResult: UInt8 = 0
    var wifiPayload: [UInt8] = ActivationFixture.wifiPayload()
    /// One status byte per code-27 chunk, in order; the last one repeats. Nil entries stay silent.
    var chunkReplies: [UInt8?] = [0]
    private var chunkIndex = 0
    var silentOnPair = false
    /// Answer code-27 chunks under the Security V2 session flag (15) instead of 12, as a device that
    /// has just stored the cloud's keys may.
    var chunkReplyUnderBoundFlag = false
    private var boundKeys: TuyaBLEKeys

    init(recorder: OrderRecorder, wrongReplyKey: Bool = false) throws {
        var deviceKeys = try TuyaBLEKeys(activationKey: ActivationFixture.key11, fixedIV: ActivationFixture.iv)
        deviceKeys.deriveActivationSession(srand: ActivationFixture.srand)
        keys = deviceKeys
        var bound = TuyaBLEKeys(credentials: TuyaBLECredentials(deviceID: ActivationFixture.devID, localKey: ActivationFixture.localKey,
                                                                uuid: ActivationFixture.uuid, secKey: ActivationFixture.secKey),
                                security: .v2)
        bound.deriveSession(credentials: TuyaBLECredentials(deviceID: ActivationFixture.devID, localKey: ActivationFixture.localKey,
                                                            uuid: ActivationFixture.uuid, secKey: ActivationFixture.secKey),
                            srand: ActivationFixture.srand)
        boundKeys = bound
        if wrongReplyKey {
            var other = try TuyaBLEKeys(activationKey: [UInt8](repeating: 0x99, count: 16), fixedIV: ActivationFixture.iv)
            other.deriveActivationSession(srand: ActivationFixture.srand)
            replyKeys = other
        }
        self.recorder = recorder
        var captured: AsyncStream<[UInt8]>.Continuation!
        notifications = AsyncStream { captured = $0 }
        sink = captured
    }

    var messages: [TuyaBLEMessage] { lock.lock(); defer { lock.unlock() }; return received }
    var sentCodes: [TuyaBLECode?] { messages.map(\.code) }

    func write(_ fragment: [UInt8]) async throws {
        guard let frame = try reassembler.feed(fragment) else { return }
        let message = try TuyaBLEMessageCodec.open(frame.body, keys: keys)
        lock.lock(); received.append(message); lock.unlock()
        respond(to: message)
    }

    func disconnect() async {
        disconnected = true
        sink.finish()
    }

    private func push(_ code: TuyaBLECode, _ payload: [UInt8], responseTo: UInt32) {
        deviceSeq += 1
        let message = TuyaBLEMessage(seq: deviceSeq, responseTo: responseTo, code: code, payload: payload)
        let sealing = (code == .sendActivateInfo && chunkReplyUnderBoundFlag) ? boundKeys : (replyKeys ?? keys)
        let body = try! TuyaBLEMessageCodec.seal(message, keys: sealing, iv: [UInt8](repeating: 7, count: 16))
        for fragment in TuyaBLEWire.fragment(body, protocolVersion: 4) { sink.yield(fragment) }
    }

    private func respond(to message: TuyaBLEMessage) {
        switch message.code {
        case .deviceInfo: push(.deviceInfo, infoPayload, responseTo: message.seq)
        case .pair:
            recorder.add("device:pair")
            if !silentOnPair { push(.pair, [pairResult], responseTo: message.seq) }
        case .fetchWifiInfo: push(.fetchWifiInfo, wifiPayload, responseTo: message.seq)
        case .sendActivateInfo:
            recorder.add("device:chunk")
            let status = chunkReplies[min(chunkIndex, chunkReplies.count - 1)]
            chunkIndex += 1
            if let status { push(.sendActivateInfo, [status], responseTo: message.seq) }
        default: break
        }
    }
}

/// Hands out one link per connect, in order; the last one repeats. Adverts: the fan's, then silence.
final class ActivationTransport: TuyaBLETransport, @unchecked Sendable {
    private let lock = NSLock()
    private var links: [TuyaBLELink]
    private let reports: [TuyaBLEAdvertReport]
    private(set) var connects = 0

    init(links: [TuyaBLELink], reports: [TuyaBLEAdvertReport]) {
        self.links = links
        self.reports = reports
    }

    func adverts() -> AsyncStream<TuyaBLEAdvertReport> {
        AsyncStream { continuation in for report in reports { continuation.yield(report) } }
    }

    func connect(_ peripheralID: String, timeout: TimeInterval) async throws -> TuyaBLELink {
        lock.lock(); defer { lock.unlock() }
        connects += 1
        guard !links.isEmpty else { throw TuyaBLEError.connectFailed("no link") }
        return links.count > 1 ? links.removeFirst() : links[0]
    }
}

struct FakeCloudFailure: Error { let detail: String }

final class FakeActivationCloud: TuyaBLEActivationCloud, @unchecked Sendable {
    let recorder: OrderRecorder
    var activateResult = ActivationFixture.activateResult()
    var failActivate: Error?
    var failSaveMeta = false
    /// The meta save never answers: it waits until its task is cancelled.
    var suspendInSaveMeta = false
    var failFetch = false
    var failRemove = false
    var fetchedSecKey: String? = ActivationFixture.secKey
    private let lock = NSLock()
    private(set) var tokenTimeZones: [String] = []
    private(set) var activateRequests: [TuyaBLEActivateRequest] = []
    private(set) var removed: [String] = []

    init(recorder: OrderRecorder) { self.recorder = recorder }

    func apiLabel(_ call: TuyaBLEActivationCall) -> String { "api." + call.rawValue }

    func createToken(homeID: String, timeZone: String) async throws -> String {
        recorder.add("cloud:token")
        lock.lock(); tokenTimeZones.append(timeZone); lock.unlock()
        return ActivationFixture.token
    }

    func authKey(uuid: String) async throws -> TuyaBLEActivationAuthKey {
        recorder.add("cloud:authKey")
        return TuyaBLEActivationAuthKey(keyHex: TuyaBLEActivationFrames.hex(ActivationFixture.key11),
                                        ivHex: TuyaBLEActivationFrames.hex(ActivationFixture.iv))
    }

    func activate(_ request: TuyaBLEActivateRequest) async throws -> TuyaBLEActivateResult {
        recorder.add("cloud:activate")
        lock.lock(); activateRequests.append(request); lock.unlock()
        if let failActivate { throw failActivate }
        return activateResult
    }

    func saveMeta(devID: String) async throws {
        recorder.add("cloud:saveMeta")
        if suspendInSaveMeta { try await Task.sleep(nanoseconds: 30_000_000_000) }
        if failSaveMeta { throw FakeCloudFailure(detail: "META") }
    }

    func fetchDevice(devID: String) async throws -> TuyaBLEFetchedDevice {
        recorder.add("cloud:fetch")
        if failFetch { throw FakeCloudFailure(detail: "FETCH") }
        return TuyaBLEFetchedDevice(localKey: ActivationFixture.localKey, secKey: fetchedSecKey)
    }

    func remove(devID: String) async throws {
        recorder.add("cloud:remove")
        lock.lock(); removed.append(devID); lock.unlock()
        if failRemove { throw FakeCloudFailure(detail: "REMOVE") }
    }

    var failResetKey = false
    /// What the bind-status call answers; nil = "not configured". `failBindStatus` makes it throw.
    var bindStatusAnswer: Bool? = false
    var failBindStatus = false
    private(set) var resetKeyRequests: [(uuid: String, mac: String, encryptedValue: String)] = []
    private(set) var bindStatusRequests: [(uuid: String, mac: String, encryptValue: String)] = []

    func resetKey(uuid: String, mac: String, encryptedValue: String) async throws -> TuyaBLEActivationAuthKey {
        recorder.add("cloud:resetKey")
        lock.lock(); resetKeyRequests.append((uuid, mac, encryptedValue)); lock.unlock()
        if failResetKey { throw FakeCloudFailure(detail: "DEVICE_ALREADY_BIND") }
        return TuyaBLEActivationAuthKey(keyHex: TuyaBLEActivationFrames.hex(ActivationFixture.resetKey),
                                        ivHex: TuyaBLEActivationFrames.hex(ActivationFixture.resetRandom))
    }

    func bindStatus(uuid: String, mac: String, encryptValue: String) async throws -> Bool? {
        recorder.add("cloud:bindStatus")
        lock.lock(); bindStatusRequests.append((uuid, mac, encryptValue)); lock.unlock()
        if failBindStatus { throw FakeCloudFailure(detail: "BIND_STATUS") }
        return bindStatusAnswer
    }
}

/// The device side of the release: opens the one code-20 frame with the cloud's reset key (any flag it
/// reports is recorded), and answers as scripted.
final class ReleaseDevice: TuyaBLELink, @unchecked Sendable {
    enum Behaviour {
        case replyStatus(UInt8), silent, disconnectAfterWrite, replyEmpty, replyUnderOtherKey
        /// A code-20 answer whose ack number is 0 (it answers none of our sequence numbers).
        case replyRefusedWithoutAck(UInt8)
    }

    let notifications: AsyncStream<[UInt8]>
    private let sink: AsyncStream<[UInt8]>.Continuation
    private let lock = NSLock()
    private var reassembler = TuyaBLEReassembler()
    private let keys: TuyaBLEKeys
    private let behaviour: Behaviour
    private(set) var received: [TuyaBLEMessage] = []
    private(set) var flags: [UInt8] = []
    private(set) var headerVersions: [UInt8] = []
    private(set) var ivs: [[UInt8]] = []
    private(set) var disconnected = false

    init(flag: UInt8 = TuyaBLEWire.securityFlagRelease, key: [UInt8] = ActivationFixture.resetKey,
         iv: [UInt8] = ActivationFixture.resetRandom, behaviour: Behaviour) throws {
        keys = try TuyaBLEKeys(releaseKey: key, iv: iv, flag: flag)
        self.behaviour = behaviour
        var captured: AsyncStream<[UInt8]>.Continuation!
        notifications = AsyncStream { captured = $0 }
        sink = captured
    }

    var messages: [TuyaBLEMessage] { lock.lock(); defer { lock.unlock() }; return received }

    func write(_ fragment: [UInt8]) async throws {
        guard let frame = try reassembler.feed(fragment) else { return }
        let message = try TuyaBLEMessageCodec.open(frame.body, keys: keys)
        lock.lock()
        received.append(message)
        flags.append(frame.body[0])
        ivs.append(Array(frame.body[1...TuyaBLEWire.blockSize]))
        headerVersions.append(frame.protocolVersion)
        lock.unlock()
        switch behaviour {
        case .replyStatus(let status): push([status], responseTo: message.seq, keys: keys)
        case .replyEmpty: push([], responseTo: message.seq, keys: keys)
        case .replyRefusedWithoutAck(let status): push([status], responseTo: 0, keys: keys)
        case .replyUnderOtherKey:
            let other = try TuyaBLEKeys(releaseKey: [UInt8](repeating: 0x99, count: 16), iv: ActivationFixture.resetRandom,
                                        flag: TuyaBLEWire.securityFlagRelease)
            push([0], responseTo: message.seq, keys: other)
        case .disconnectAfterWrite: sink.finish()
        case .silent: break
        }
    }

    func disconnect() async {
        disconnected = true
        sink.finish()
    }

    private func push(_ payload: [UInt8], responseTo: UInt32, keys: TuyaBLEKeys) {
        let message = TuyaBLEMessage(seq: 100, responseTo: responseTo, code: .release, payload: payload)
        let body = try! TuyaBLEMessageCodec.seal(message, keys: keys, iv: [UInt8](repeating: 7, count: 16))
        for fragment in TuyaBLEWire.fragment(body, protocolVersion: TuyaBLEWire.releaseHeaderVersion) { sink.yield(fragment) }
    }
}

final class FakeKeyStore: TuyaBLEActivationKeyStore, @unchecked Sendable {
    let recorder: OrderRecorder
    var fail = false
    private let lock = NSLock()
    private(set) var stored: [String] = []
    private(set) var discarded: [String] = []
    init(recorder: OrderRecorder) { self.recorder = recorder }

    func store(devID: String, localKey: String, secKey: String) throws {
        recorder.add("store")
        if fail { throw TuyaBLEError.invalidValue("store") }
        lock.lock(); stored.append(devID); lock.unlock()
    }

    func discard(devID: String) {
        lock.lock(); discarded.append(devID); lock.unlock()
    }
}
