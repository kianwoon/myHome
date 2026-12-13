import Foundation

// Configuration, collaborator protocols and the redacting log of the BLE activation.

/// Every tunable of the activation. The host supplies all of it (no defaults here); `Codable` so an
/// app can read it from its configuration file.
public struct TuyaBLEActivationConfig: Sendable, Codable, Equatable {
    /// Listening for the device's advert before connecting.
    public var findTimeoutSeconds: Double
    public var connectTimeoutSeconds: Double
    /// Waiting for the reply to one request (DEVICE_INFO, PAIR, code 26).
    public var responseTimeoutSeconds: Double
    /// Waiting for the reply to one code-27 chunk.
    public var chunkTimeoutSeconds: Double
    /// PAIR byte after the beacon byte: 1 (SDK 5.17.2 layout) or 5 (Smart Life 4.8 capture).
    public var pairMarker: Int
    /// Hex of the bytes after the PAIR verify field: empty (SDK) or `020001` (capture).
    public var pairTrailerHex: String
    /// The activation token is sent as `token[tokenStart..<tokenEnd]` when it is at least `tokenEnd` long.
    public var tokenStart: Int
    public var tokenEnd: Int
    /// Smallest code-27 packet size, whatever the device reports.
    public var packetMaxSizeFloor: Int
    /// `offset` ("+08:00") or `identifier` ("Asia/Singapore"): the token call's `timeZone` text.
    public var timeZoneStyle: String
    /// The activation answer's `resultCode` that means the device was already activated over Wi-Fi:
    /// no keys are sent, and the record is never removed.
    public var wifiActiveResultCode: String
    /// Overrides of the DEVICE_INFO request (marker = version << 4, capacity bytes). Absent: the
    /// same defaults the normal Bluetooth session uses.
    public var deviceInfoMarker: Int?
    public var deviceInfoCapacity: Int?

    public init(findTimeoutSeconds: Double, connectTimeoutSeconds: Double, responseTimeoutSeconds: Double,
                chunkTimeoutSeconds: Double, pairMarker: Int, pairTrailerHex: String, tokenStart: Int,
                tokenEnd: Int, packetMaxSizeFloor: Int, timeZoneStyle: String, wifiActiveResultCode: String,
                deviceInfoMarker: Int? = nil, deviceInfoCapacity: Int? = nil) {
        self.wifiActiveResultCode = wifiActiveResultCode
        self.findTimeoutSeconds = findTimeoutSeconds
        self.connectTimeoutSeconds = connectTimeoutSeconds
        self.responseTimeoutSeconds = responseTimeoutSeconds
        self.chunkTimeoutSeconds = chunkTimeoutSeconds
        self.pairMarker = pairMarker
        self.pairTrailerHex = pairTrailerHex
        self.tokenStart = tokenStart
        self.tokenEnd = tokenEnd
        self.packetMaxSizeFloor = packetMaxSizeFloor
        self.timeZoneStyle = timeZoneStyle
        self.deviceInfoMarker = deviceInfoMarker
        self.deviceInfoCapacity = deviceInfoCapacity
    }

    public static let timeZoneStyleOffset = "offset"
    public static let timeZoneStyleIdentifier = "identifier"

    /// Throws `invalidValue(<key>)` for a value that cannot be used.
    public func validate() throws {
        for (key, seconds) in [("findTimeoutSeconds", findTimeoutSeconds), ("connectTimeoutSeconds", connectTimeoutSeconds),
                               ("responseTimeoutSeconds", responseTimeoutSeconds), ("chunkTimeoutSeconds", chunkTimeoutSeconds)]
        where !(seconds > 0) || (try? TuyaBLETimeout.nanoseconds(seconds)) == nil {
            throw TuyaBLEError.invalidValue(key)
        }
        guard (0...Int(UInt8.max)).contains(pairMarker) else { throw TuyaBLEError.invalidValue("pairMarker") }
        guard TuyaBLEActivationFrames.hexDecode(pairTrailerHex) != nil else { throw TuyaBLEError.invalidValue("pairTrailerHex") }
        guard tokenStart >= 0, tokenEnd > tokenStart else { throw TuyaBLEError.invalidValue("tokenEnd") }
        guard packetMaxSizeFloor > 0 else { throw TuyaBLEError.invalidValue("packetMaxSizeFloor") }
        guard !wifiActiveResultCode.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw TuyaBLEError.invalidValue("wifiActiveResultCode")
        }
        guard [Self.timeZoneStyleOffset, Self.timeZoneStyleIdentifier].contains(timeZoneStyle) else {
            throw TuyaBLEError.invalidValue("timeZoneStyle")
        }
        if let marker = deviceInfoMarker {
            guard (1...Int(UInt8.max)).contains(marker), marker & Int(TuyaBLEWire.headerMarkerLowMask) == 0 else {
                throw TuyaBLEError.invalidValue("deviceInfoMarker")
            }
        }
        if let capacity = deviceInfoCapacity {
            guard (1...Int(UInt16.max)).contains(capacity) else { throw TuyaBLEError.invalidValue("deviceInfoCapacity") }
        }
    }

    var pairLayout: TuyaBLEActivationPairLayout {
        TuyaBLEActivationPairLayout(marker: UInt8(clamping: pairMarker),
                                    trailer: TuyaBLEActivationFrames.hexDecode(pairTrailerHex) ?? [])
    }

    var handshake: TuyaBLEHandshake {
        let base = TuyaBLEHandshake()
        return TuyaBLEHandshake(deviceInfoMarker: deviceInfoMarker.map { UInt8(clamping: $0) } ?? base.deviceInfoMarker,
                                deviceInfoCapacity: deviceInfoCapacity.map { UInt16(clamping: $0) } ?? base.deviceInfoCapacity)
    }

    /// Timeouts for the normal session that verifies the result (flags 14/15).
    func sessionConfig(ivSource: @escaping TuyaBLEIVSource) -> TuyaBLEConfig {
        TuyaBLEConfig(findTimeout: findTimeoutSeconds, connectTimeout: connectTimeoutSeconds,
                      responseTimeout: responseTimeoutSeconds, confirmTimeout: responseTimeoutSeconds, ivSource: ivSource)
    }

    /// The token call's time zone text for `zone` at `date`.
    func timeZoneText(_ zone: TimeZone, at date: Date) -> String {
        guard timeZoneStyle == Self.timeZoneStyleOffset else { return zone.identifier }
        let seconds = zone.secondsFromGMT(for: date)
        let minutes = abs(seconds) / 60
        return String(format: "%@%02d:%02d", seconds < 0 ? "-" : "+", minutes / 60, minutes % 60)
    }

    /// The token as the activation call wants it.
    func activationToken(_ token: String) -> String {
        guard token.count >= tokenEnd else { return token }
        let start = token.index(token.startIndex, offsetBy: tokenStart)
        let end = token.index(token.startIndex, offsetBy: tokenEnd)
        return String(token[start..<end])
    }
}

// MARK: - Collaborators

/// The cloud calls, by role (the log names them by their API name when the cloud supplies it).
public enum TuyaBLEActivationCall: String, CaseIterable, Sendable {
    case createToken, authKey, activate, saveMeta, fetchDevice, remove, resetKey, bindStatus
}

/// The cloud calls the activation makes. The host adapts its Tuya client to this. An error a
/// call throws must carry codes only (it is logged and shown).
public protocol TuyaBLEActivationCloud: Sendable {
    /// The API name (and version) of a call, for the diagnostic log.
    func apiLabel(_ call: TuyaBLEActivationCall) -> String
    /// `s.m.gw.token.create`: the activation token of `homeID`. A secret: only its length is logged.
    func createToken(homeID: String, timeZone: String) async throws -> String
    /// `m.thing.device.auth.key.get`. Throws when the cloud answers with an error code.
    func authKey(uuid: String) async throws -> TuyaBLEActivationAuthKey
    /// `thing.m.dm.device.active`.
    func activate(_ request: TuyaBLEActivateRequest) async throws -> TuyaBLEActivateResult
    /// `thing.m.device.meta.save` (the secure-channel flag).
    func saveMeta(devID: String) async throws
    /// `thing.m.device.get`: the keys the cloud now holds.
    func fetchDevice(devID: String) async throws -> TuyaBLEFetchedDevice
    /// `thing.m.device.reset` without factory reset: removes a half-created record.
    func remove(devID: String) async throws
    /// `m.thing.device.reset.key.get`: the key (`keyHex` = resetKey) and IV (`ivHex` = random) of the
    /// release frame. `encryptedValue` is the upper-case hex of the advert's product bytes. Throws when
    /// the cloud answers with an error code (for example DEVICE_ALREADY_BIND). Secrets.
    func resetKey(uuid: String, mac: String, encryptedValue: String) async throws -> TuyaBLEActivationAuthKey
    /// `thing.m.device.bind.status.get`: whether the cloud holds a binding for the device; nil when
    /// the call is not configured. Diagnostic only: the answer is logged, nothing decides on it.
    func bindStatus(uuid: String, mac: String, encryptValue: String) async throws -> Bool?
}

extension TuyaBLEActivationCloud {
    public func apiLabel(_ call: TuyaBLEActivationCall) -> String { call.rawValue }
    public func bindStatus(uuid: String, mac: String, encryptValue: String) async throws -> Bool? { nil }
}

/// Where the keys go before they are sent to the device, so a crash between the code-27 ack and the
/// cloud fetch cannot lose them.
public protocol TuyaBLEActivationKeyStore: Sendable {
    func store(devID: String, localKey: String, secKey: String) throws
    func discard(devID: String)
}

/// What the activator needs to know about the device it was pointed at.
public struct TuyaBLEActivationTarget: Equatable, Sendable {
    public let peripheralID: String
    public let uuid: String
    /// The advert's Security V2 "supported" bit (frame control byte 1 bit 2), when it was decoded.
    public let securityV2Supported: Bool?
    /// The advert's Security V2 "enabled" bit (frame control byte 1 bit 3). With "supported" it picks the
    /// release frame's flag (16, else 1).
    public let securityV2Enabled: Bool?
    /// The FD50 product bytes, which the release's cloud calls take as hex. Nil: release cannot run.
    public let productIDRaw: [UInt8]?

    public init(peripheralID: String, uuid: String, securityV2Supported: Bool?,
                securityV2Enabled: Bool? = nil, productIDRaw: [UInt8]? = nil) {
        self.peripheralID = peripheralID
        self.uuid = uuid
        self.securityV2Supported = securityV2Supported
        self.securityV2Enabled = securityV2Enabled
        self.productIDRaw = productIDRaw
    }
}

// MARK: - Log

/// A diagnostic text of every step: API names, result codes, byte lengths and flag bits. Lines
/// are built from facts, never from key material; as a second line of defence every secret the
/// activator learns is registered, and any appearance of it (text or hex, either case) is
/// replaced when the text is read.
public final class TuyaBLEActivationLog: @unchecked Sendable {
    public static let redaction = "<redacted>"
    /// Secrets shorter than this are not scrubbed (they would match everywhere).
    static let minimumSecretLength = 6

    private let lock = NSLock()
    private var lines: [String] = []
    private var secrets: [String] = []
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    public func add(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        lines.append(ISO8601DateFormatter().string(from: now()) + " " + line)
    }

    public func register(secret: String) {
        guard secret.count >= Self.minimumSecretLength else { return }
        lock.lock(); defer { lock.unlock() }
        secrets.append(secret)
    }

    public func register(secret bytes: [UInt8]) {
        guard bytes.count * 2 >= Self.minimumSecretLength else { return }
        let lower = TuyaBLEActivationFrames.hex(bytes)
        register(secret: lower)
        register(secret: lower.uppercased())
        register(secret: Data(bytes).base64EncodedString())
        if let text = String(bytes: bytes, encoding: .utf8) { register(secret: text) }
    }

    /// The whole log with every registered secret replaced.
    public var text: String {
        lock.lock(); defer { lock.unlock() }
        return scrubbed(lines.joined(separator: "\n"))
    }

    /// `text` with every registered secret replaced (for messages shown outside the log).
    public func scrub(_ text: String) -> String {
        lock.lock(); defer { lock.unlock() }
        return scrubbed(text)
    }

    private func scrubbed(_ text: String) -> String {
        var out = text
        for secret in secrets.sorted(by: { $0.count > $1.count }) {
            out = out.replacingOccurrences(of: secret, with: Self.redaction)
        }
        return out
    }

    public var lineCount: Int {
        lock.lock(); defer { lock.unlock() }
        return lines.count
    }
}
