// The three steps of adding a new Briturn light, each started on its own and each opening (and
// closing) its own Bluetooth link, so a failed Wi-Fi step never strands the Bluetooth-only one:
//   check          cmd 30, 31, 7 + the read-only cloud bind state; nothing on the light changes
//   scanWifi       cmd 1
//   connectWifi    cmd 2, 4, poll 3, cloud server, cmd 5, poll 7, then poll the cloud `wifi/add`
//   addBluetoothOnly   cmd 9 (or 28) then the cloud `ble/add`
// Everything the doc marks unconfirmed is logged (shape only, no secrets) so a live light shows it.

import BriturnCloud
import Foundation

public enum BriturnAddFailure: Equatable, Sendable {
    /// The link or a command failed; carries a short reason (no secrets).
    case link(String)
    /// The router never reached a joined state (weak signal, wrong password, ...).
    case routerJoin(lastState: Int?)
    case serverUnavailable(String)
    /// Joined and the server was set, but the cloud never showed the light online.
    case notOnline
    /// The cloud refused; the numeric code only.
    case cloud(String)
    case lightAlreadyInHome
    /// The light answered the net-type command with a non-zero code.
    case netTypeRejected(Int)
    /// The light has been on longer than `maxPoweredSeconds`: switch it off and on, then add again.
    case needsPowerCycle(seconds: Int)
}

public enum BriturnAddOutcome: Equatable, Sendable {
    case added(deviceID: Int?, viaWifi: Bool)
    case failed(BriturnAddFailure)
    case aborted
}

public struct BriturnCheckReport: Equatable, Sendable {
    public var advert: BLEAdvertInfo?
    public var netState: BriturnNetState?
    /// Types of the cmd 30 attributes (values stay out of the log).
    public var attributeTypes: [Int] = []
    public var supportedCommands: [Int] = []
    public var supportsBluetoothOnly = false
    /// Header version that got an answer (nil: none did).
    public var answeredHeaderVersion: UInt8?
    public var bindState: BriturnBindState?
    public var bindError: String?
    /// The reply's MAC (or the advert's) is already one of the account's lights.
    public var alreadyInHome = false
    /// Any command of the check got a reply.
    public var lightAnswered: Bool { answeredHeaderVersion != nil }
}

public actor BriturnAddFlow {
    private enum Abort: Error { case failure(BriturnAddFailure) }

    private let transport: any BriturnProvisionTransport
    private let cloud: any BriturnAddCloud
    private let config: BriturnAddConfig
    private let name: String
    private let advert: BLEAdvertInfo?
    private let knownMACs: Set<String>
    private let log: BriturnAddLog
    private var version: UInt8
    private var settled = false
    private var supported: [Int]?
    private var attributeTypes: [Int] = []
    private var lastNetState: BriturnNetState?
    /// The account's home, resolved by `prepare()` before the light is touched.
    private var preparedHome: Int?
    /// `version` borrowed from a light of the same product already in the home (nil: none, left out).
    private var preparedVersion: Int?

    /// `knownMACs`: the account's lights, 12 lowercase hex digits each (a light already there is refused).
    public init(transport: any BriturnProvisionTransport, cloud: any BriturnAddCloud, config: BriturnAddConfig,
                name: String, advert: BLEAdvertInfo?, knownMACs: Set<String>, log: BriturnAddLog) {
        self.transport = transport
        self.cloud = cloud
        self.config = config
        self.name = name
        self.advert = advert
        self.knownMACs = knownMACs
        self.log = log
        version = BriturnFrame.writeVersion(bleVersion: advert?.bleVersion)
    }

    // MARK: - Step 1: check (read only)

    public func check() async -> BriturnCheckReport {
        var report = BriturnCheckReport()
        report.advert = advert
        log.add(advert.map { "advert: \($0.summary)" } ?? "advert: not parsed (manufacturer data missing or not Zengge)")
        log.add("header version for writes: \(version)")
        do {
            try await transport.connect(timeout: config.connectTimeoutSeconds)
            log.add("link: connected")
            try await readCapabilities()
            let state = try await readNetState()
            report.netState = state
            if let state, let reported = Self.normalizedMAC(state.mac), let heard = advert?.mac, reported != heard {
                log.add("MAC differs: advert \(heard), cmd 7 \(reported) (the advert offsets may be wrong)")
            }
            report.attributeTypes = attributeTypes
            report.supportedCommands = supported ?? []
            // Briturn's app offers Bluetooth local mode by the advert's manufacturer id (Wi-Fi+BLE and
            // BLE-only lists), not by cmd 31: live, an AK001 light listed neither cmd 9 nor 28.
            let manufacturer = advert?.manufacturerID
            let byManufacturer = manufacturer.map {
                config.wifiBleManufacturers.contains($0) || (config.bleManufacturers ?? []).contains($0)
            } ?? false
            report.supportsBluetoothOnly = byManufacturer
            report.answeredHeaderVersion = settled ? version : nil
            log.add("bluetooth-only supported=\(byManufacturer) (manufacturer 0x\(String(manufacturer ?? 0, radix: 16)); cmd 9/28 listed=\(BriturnReplyParser.supportsBluetoothOnly(supported ?? [])))")
        } catch {
            log.add("check: link failed (\(Self.describe(error)))")
        }
        await transport.disconnect()
        let mac = Self.normalizedMAC(report.netState?.mac ?? advert?.mac)
        report.alreadyInHome = mac.map { knownMACs.contains($0) } ?? false
        if report.alreadyInHome { log.add("this light's MAC is already one of the account's lights") }
        if let mac {
            do {
                let uuid = report.netState?.uuid
                report.bindState = try await cloud.bindState(entityType: BriturnAddEndpoint.wifiEntityType, uuid: uuid,
                                                             mac: cloudMAC(report.netState))
                log.add("cloud bind/state: \(Self.describe(report.bindState)) (uuid sent=\(uuid != nil), mac=\(mac))")
            } catch {
                report.bindError = Self.cloudCode(error)
                log.add("cloud bind/state failed: \(report.bindError ?? "?")")
            }
        }
        lastNetState = report.netState
        return report
    }

    // MARK: - Wi-Fi scan

    public func scanWifi() async throws -> [BriturnWifiNetwork] {
        try await withLink {
            let reply = try await ask(BriturnCommand.wifiList, BriturnProvisionPayload.emptyJSONString,
                                      timeout: config.replyTimeoutSeconds, fallback: true)
            guard let reply, let list = BriturnReplyParser.wifiList(reply) else {
                log.add("cmd 1: reply is not a network list (\(reply?.count ?? 0) bytes, code=\(reply.flatMap(BriturnReplyParser.code).map(String.init) ?? "-"))")
                throw Abort.failure(.link("wifi-list-unreadable"))
            }
            let readings = list.compactMap(\.rssi)
            log.add("cmd 1: \(list.count) networks, r range=\(readings.min().map(String.init) ?? "-")...\(readings.max().map(String.init) ?? "-"), a values=\(Set(list.compactMap(\.a)).sorted())")
            return Array(list.sorted { ($0.rssi ?? Int.min) > ($1.rssi ?? Int.min) }.prefix(config.scanMaxNetworks))
        }
    }

    // MARK: - Step 2: Wi-Fi

    public func connectWifi(ssid: String, password: String, bssid: String? = nil) async -> BriturnAddOutcome {
        var netState: BriturnNetState?
        var uuid = ""
        do {
            try await withLink {
                try await prepare()
                // Live (2026-12-14): a light on for 1901 s joined Wi-Fi but never reached the cloud;
                // power-cycled (20 s) it was online in 46 s. Briturn's app refuses > 300 s too.
                if let limit = config.maxPoweredSeconds, let seconds = lastNetState?.secondsSincePowerOn, seconds > limit {
                    log.add("light on for \(seconds)s > \(limit)s: asking for a power cycle before changing anything")
                    throw Abort.failure(.needsPowerCycle(seconds: seconds))
                }
                try Task.checkCancellation()
                _ = try await ask(BriturnCommand.disconnectWifi, [], expectReply: false)
                log.add("cmd 2 sent; settling \(config.disconnectSettleSeconds)s")
                try await Task.sleep(for: .seconds(config.disconnectSettleSeconds))
                _ = try await ask(BriturnCommand.setRouter,
                                  BriturnProvisionPayload.setRouter(ssid: ssid, password: password, bssid: bssid),
                                  expectReply: false)
                log.add("cmd 4 sent (credentials not logged)")
                try await pollJoin()
                let server = try await resolveServer()
                uuid = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                _ = try await ask(BriturnCommand.setServer,
                                  BriturnProvisionPayload.setServer(ip: server.ip, port: server.port, uuid: uuid, app: config.serverApp),
                                  expectReply: false)
                log.add("cmd 5 sent (server \(server.ip):\(server.port), uuid generated, app field \(config.serverApp == nil ? "omitted" : "sent"))")
                netState = try await pollNetState(sentUUID: uuid)
            }
        } catch { return outcome(for: error) }
        do {
            return try await pollCloud(netState: netState ?? lastNetState, uuid: uuid)
        } catch { return outcome(for: error) }
    }

    private func pollCloud(netState: BriturnNetState?, uuid: String) async throws -> BriturnAddOutcome {
        let fields = try addFields(netState: netState, uuid: netState?.uuid ?? uuid)
        log.add("cloud wifi/add body keys: \(Self.keyNames(BriturnAddBody.wifiAdd(fields)))")
        var lastCode: String?
        var answered = false
        for attempt in 1...config.cloudPollAttempts {
            try Task.checkCancellation()
            do {
                let result = try await cloud.addWifiLight(fields)
                answered = true
                log.add("cloud wifi/add #\(attempt): online=\(result.online.map(String.init) ?? "-") deviceId=\(result.deviceID != nil) keys=\(result.keys)")
                if result.online == true { return .added(deviceID: result.deviceID, viaWifi: true) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastCode = Self.cloudCode(error)
                log.add("cloud wifi/add #\(attempt) failed: \(lastCode ?? "?")")
                // The cloud refused the request itself (not "not online yet"): asking again won't change it.
                if case BriturnCloudError.invalidResponse? = error as? BriturnCloudError {
                    return .failed(.cloud(lastCode ?? Self.cloudCode(error)))
                }
            }
            if attempt < config.cloudPollAttempts {
                try await Task.sleep(for: .seconds(config.cloudPollIntervalSeconds))
            }
        }
        if !answered, let lastCode { return .failed(.cloud(lastCode)) }
        return .failed(.notOnline)
    }

    private func pollJoin() async throws {
        var lastState: Int?
        var replies = 0
        for attempt in 1...config.joinPollAttempts {
            try Task.checkCancellation()
            do {
                let reply = try await ask(BriturnCommand.wifiState, BriturnProvisionPayload.emptyJSONString,
                                          timeout: config.replyTimeoutSeconds)
                if reply != nil { replies += 1 }
                if let reply, let state = BriturnReplyParser.wifiState(reply) {
                    lastState = state
                    log.add("cmd 3 #\(attempt): state=\(state)")
                    if config.joinSuccessStates.contains(state) { return }
                } else {
                    log.add("cmd 3 #\(attempt): reply without a state (code=\(reply.flatMap(BriturnReplyParser.code).map(String.init) ?? "-"))")
                }
            } catch let error as BriturnProvisionError {
                if case .timeout = error { log.add("cmd 3 #\(attempt): no reply") } else { throw error }
            }
            if attempt < config.joinPollAttempts { try await Task.sleep(for: .seconds(config.joinPollIntervalSeconds)) }
        }
        // A light that never answered cmd 3 says nothing about the Wi-Fi: report the link, not the router.
        if replies == 0 { throw Abort.failure(.link("wifi-state-no-reply")) }
        throw Abort.failure(.routerJoin(lastState: lastState))
    }

    private func resolveServer() async throws -> (ip: String, port: Int) {
        let servers = try await cloud.wifiServers()
        log.add("cloud wifi/server keys: \(servers.values.keys.sorted()); using \(config.serverKey)")
        guard let value = servers.values[config.serverKey] else { throw Abort.failure(.serverUnavailable("key-missing")) }
        for (key, other) in servers.values.sorted(by: { $0.key < $1.key }) { log.add("cloud wifi/server \(key) = \(other)") }
        guard let parsed = Self.parseServer(value) else { throw Abort.failure(.serverUnavailable("unparsable")) }
        log.add("server for cmd 5: \(parsed.ip):\(parsed.port)")
        return parsed
    }

    /// Briturn's server text is `<protocol>,<port>,<host>` (live 2026-12-14: working lights report
    /// `AT+SOCKB` = `TCP,8816,<host>`; sending parts[0] set the new light's host to "TCP"), or the
    /// older `<host>,<port>`. The host is the part that is neither the port nor the protocol.
    static func parseServer(_ value: String) -> (ip: String, port: Int)? {
        let parts = value.split(separator: ",", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let portIndex = parts.firstIndex(where: { Int($0) != nil }), let port = Int(parts[portIndex]) else { return nil }
        let hostIndex = portIndex + 1 < parts.count ? portIndex + 1 : portIndex - 1
        guard parts.indices.contains(hostIndex), !parts[hostIndex].isEmpty else { return nil }
        return (parts[hostIndex], port)
    }

    private func pollNetState(sentUUID: String) async throws -> BriturnNetState? {
        var last: BriturnNetState?
        for attempt in 1...config.netStatePollAttempts {
            try Task.checkCancellation()
            do {
                if let reply = try await ask(BriturnCommand.netState, BriturnProvisionPayload.emptyJSONString,
                                             timeout: config.replyTimeoutSeconds),
                   let state = BriturnReplyParser.netState(reply) {
                    last = state
                    log.add("cmd 7 #\(attempt): code=\(state.code.map(String.init) ?? "-") LANcode=\(state.lanCode.map(String.init) ?? "-") WANcode=\(state.wanCode.map(String.init) ?? "-") uuid=\(state.uuid == nil ? "absent" : (state.uuid == sentUUID ? "matches" : "differs"))")
                    if state.isSuccess { return state }
                } else {
                    log.add("cmd 7 #\(attempt): unreadable reply")
                }
            } catch let error as BriturnProvisionError {
                if case .timeout = error { log.add("cmd 7 #\(attempt): no reply") } else { throw error }
            }
            if attempt < config.netStatePollAttempts { try await Task.sleep(for: .seconds(config.netStatePollIntervalSeconds)) }
        }
        log.add("cmd 7: never reported success; continuing to the cloud with what the light last said")
        return last
    }

    // MARK: - Step 3: Bluetooth only

    public func addBluetoothOnly() async -> BriturnAddOutcome {
        var netState: BriturnNetState?
        do {
            try await withLink {
                try await prepare()
                netState = lastNetState
                let protocol2 = advert.map { config.protocol2Manufacturers.contains($0.manufacturerID) } ?? false
                let listed = supported ?? []
                let wanted = Int(protocol2 ? BriturnCommand.netTypeProtocol2 : BriturnCommand.netType)
                if !listed.contains(wanted) {
                    log.add("note: the manufacturer picks cmd \(wanted) but cmd 31 does not list it (\(listed)); sending it anyway")
                }
                try Task.checkCancellation()
                if protocol2 {
                    _ = try await ask(BriturnCommand.netTypeProtocol2, BriturnProvisionPayload.netTypeProtocol2(), expectReply: false)
                    log.add("cmd 28 sent (protocol 2 manufacturer), no reply expected")
                } else {
                    do {
                        let reply = try await ask(BriturnCommand.netType, BriturnProvisionPayload.netType(),
                                                  timeout: config.replyTimeoutSeconds)
                        let code = reply.flatMap(BriturnReplyParser.code)
                        log.add("cmd 9 sent; reply code=\(code.map(String.init) ?? "-")")
                        if let code, code != 0 { throw Abort.failure(.netTypeRejected(code)) }
                    } catch let error as BriturnProvisionError {
                        if case .timeout = error { log.add("cmd 9 sent; no reply (continuing)") } else { throw error }
                    }
                }
            }
            let fields = try addFields(netState: netState, uuid: netState?.uuid)
            let encryptType = advert.map { config.wifiBleManufacturers.contains($0.manufacturerID) } == true
                ? BriturnAddEndpoint.encryptTypeWifiBle : BriturnAddEndpoint.encryptTypeBleOnly
            log.add("cloud ble/add body keys: \(Self.keyNames(BriturnAddBody.bleAdd(fields, encryptType: encryptType))) encryptType=\(encryptType)")
            let result = try await cloud.addBluetoothLight(fields, encryptType: encryptType)
            log.add("cloud ble/add: deviceId=\(result.deviceID != nil) keys=\(result.keys)")
            return .added(deviceID: result.deviceID, viaWifi: false)
        } catch { return outcome(for: error) }
    }

    // MARK: - Shared

    /// Opens the link, runs `body`, always closes the link.
    private func withLink<T>(_ body: () async throws -> T) async throws -> T {
        do {
            try await transport.connect(timeout: config.connectTimeoutSeconds)
            log.add("link: connected")
            let value = try await body()
            await transport.disconnect()
            return value
        } catch {
            await transport.disconnect()
            throw error
        }
    }

    /// Everything that can stop the step, resolved before the light is changed: the light answers,
    /// its identity agrees with the advert, it is not on the account yet, and the cloud gives a home.
    private func prepare() async throws {
        if supported == nil { try await readCapabilities() }
        let state = try await readNetState()
        guard let state else { throw Abort.failure(.link("light-silent")) }
        guard state.isSuccess else { throw Abort.failure(.link("net-state-code-\(state.code.map(String.init) ?? "none")")) }
        lastNetState = state
        guard let advert else { throw Abort.failure(.link("no-advert-identity")) }
        let mac = Self.normalizedMAC(state.mac ?? advert.mac)
        // The light's own cmd 7 MAC is the identity: live (2026-12-14) the advert bytes on iOS did not
        // hold the MAC at the offsets read, while cmd 7 matched the account's other lights.
        if let reported = Self.normalizedMAC(state.mac), reported != advert.mac {
            log.add("MAC differs: advert \(advert.mac), cmd 7 \(reported); using cmd 7")
        }
        if let mac, knownMACs.contains(mac) { throw Abort.failure(.lightAlreadyInHome) }
        if let seconds = state.secondsSincePowerOn { log.add("light powered for \(seconds)s (the Android app rejects > 300 on the legacy path)") }
        let home = try await cloud.firstHomeID()
        preparedHome = home
        if let product = state.lverProductID ?? advert.productID as Int? {
            preparedVersion = await cloud.referenceVersion(homeID: home, productID: product, moduleID: state.moduleID)
            log.add("productId \(product) (\(state.lverProductID == nil ? "advert" : "lver")), version \(preparedVersion.map(String.init) ?? "none in home")")
        }
        try Task.checkCancellation()
    }

    private func readCapabilities() async throws {
        do {
            if let reply = try await ask(BriturnCommand.extendedAttributes, [], timeout: config.replyTimeoutSeconds, fallback: true) {
                let attributes = BriturnReplyParser.extendedAttributes(reply)
                attributeTypes = attributes.map(\.type)
                log.add("cmd 30: \(reply.count) bytes, attribute types=\(attributeTypes) lengths=\(attributes.map(\.value.count))")
            }
        } catch is CancellationError { throw CancellationError()
        } catch { log.add("cmd 30: \(Self.describe(error))") }
        do {
            if let reply = try await ask(BriturnCommand.supportedCommands, [], timeout: config.replyTimeoutSeconds, fallback: true) {
                supported = BriturnReplyParser.supportedCommands(reply)
                log.add("cmd 31: \(reply.count) bytes hex=\(reply.map { String(format: "%02x", $0) }.joined()) -> ids=\(supported ?? [])")
            }
        } catch is CancellationError { throw CancellationError()
        } catch { log.add("cmd 31: \(Self.describe(error))") }
    }

    private func readNetState() async throws -> BriturnNetState? {
        do {
            guard let reply = try await ask(BriturnCommand.netState, BriturnProvisionPayload.emptyJSONString,
                                            timeout: config.replyTimeoutSeconds, fallback: true) else { return nil }
            guard let state = BriturnReplyParser.netState(reply) else {
                log.add("cmd 7: \(reply.count) bytes, not JSON")
                return nil
            }
            log.add("cmd 7: code=\(state.code.map(String.init) ?? "-") MAC=\(state.mac ?? "-") MID=\(state.moduleID ?? "-") lver=\(state.lverText ?? state.lver.map(String.init) ?? "-") time=\(state.secondsSincePowerOn.map(String.init) ?? "-") aesVer=\(state.aesVer.map(String.init) ?? "-") iconFlage=\(state.iconFlag.map(String.init) ?? "-") LANcode=\(state.lanCode.map(String.init) ?? "-") WANcode=\(state.wanCode.map(String.init) ?? "-") uuid=\(state.uuid == nil ? "absent" : "present") keys=\(state.keys)")
            return state
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log.add("cmd 7: \(Self.describe(error))")
            return nil
        }
    }

    /// One command. `fallback`: until some reply has arrived, a timeout is retried once with the
    /// other header version, and the version that answers is kept.
    @discardableResult
    private func ask(_ command: UInt8, _ payload: [UInt8], expectReply: Bool = true,
                     timeout: TimeInterval = 0, fallback: Bool = false) async throws -> [UInt8]? {
        try Task.checkCancellation()
        // Until a header version has answered, the first try is only a short probe: the wrong
        // header never answers (live: every add waited the full reply timeout, then the other
        // header answered in ~1.5 s), so there is no point waiting the whole timeout on it.
        let firstTry = fallback && !settled ? min(timeout, config.headerProbeSeconds ?? timeout) : timeout
        do {
            let reply = try await transport.request(command: command, payload: payload, version: version,
                                                    expectReply: expectReply, timeout: firstTry)
            if expectReply, reply != nil { settled = true }
            return reply
        } catch BriturnProvisionError.timeout where fallback && !settled {
            let other: UInt8 = version == 0 ? 1 : 0
            log.add("cmd \(command): no reply with header \(version); retrying with header \(other)")
            do {
                let reply = try await transport.request(command: command, payload: payload, version: other,
                                                        expectReply: true, timeout: timeout)
                if reply != nil { version = other; settled = true; log.add("header \(other) answered; using it from now on") }
                return reply
            } catch BriturnProvisionError.timeout where firstTry < timeout {
                // Neither answered: the first header may just be slow, so give it the full wait once.
                log.add("cmd \(command): header \(other) silent too; retrying header \(version) with the full timeout")
                let reply = try await transport.request(command: command, payload: payload, version: version,
                                                        expectReply: true, timeout: timeout)
                if reply != nil { settled = true }
                return reply
            }
        }
    }

    private func cloudMAC(_ state: BriturnNetState?) -> String {
        state?.mac ?? advert?.macWithColons ?? ""
    }

    /// The add-body fields. Unknown sources (securityId, attributes, extend, icType) are left out.
    private func addFields(netState: BriturnNetState?, uuid: String?) throws -> BriturnAddFields {
        guard let advert, let homeID = preparedHome else { throw Abort.failure(.link("no-advert-identity")) }
        // Live (2026-12-14) the advert's productId/firmware offsets were wrong on iOS; the light's own
        // cmd 7 values match the account's existing records, so they win.
        var extra = netState?.cloudFields() ?? [:]
        if extra["firmwareVer"] == nil { extra["firmwareVer"] = advert.firmwareVersion }
        if let preparedVersion { extra["version"] = preparedVersion }
        let product = (netState ?? lastNetState)?.lverProductID ?? advert.productID
        return BriturnAddFields(homeID: homeID, name: name, mac: cloudMAC(netState), productID: product,
                                uuid: uuid, extra: extra)
    }

    private func outcome(for error: Error) -> BriturnAddOutcome {
        if error is CancellationError { return .aborted }
        if case Abort.failure(let failure) = error { log.add("failed: \(failure)"); return .failed(failure) }
        if error is BriturnProvisionError { log.add("link error: \(Self.describe(error))"); return .failed(.link(Self.describe(error))) }
        log.add("cloud error: \(Self.cloudCode(error))")
        return .failed(.cloud(Self.cloudCode(error)))
    }

    // MARK: - Pure helpers

    /// 12 lowercase hex digits from "AA:BB:..", "aa-bb-.." or plain; nil otherwise.
    public static func normalizedMAC(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let digits = raw.lowercased().filter { $0 != ":" && $0 != "-" }
        return digits.count == 12 && digits.allSatisfy({ $0.isHexDigit && $0.isASCII }) ? digits : nil
    }

    /// A short, secret-free code for the screen.
    public static func errorCode(_ error: Error) -> String {
        if case Abort.failure(let failure) = error { return "\(failure)" }
        if error is BriturnProvisionError { return describe(error) }
        if error is CancellationError { return "cancelled" }
        return cloudCode(error)
    }

    static func keyNames(_ body: [String: Any]) -> [String] { body.keys.sorted() }

    static func cloudCode(_ error: Error) -> String {
        (error as? BriturnCloudError)?.code ?? "UNKNOWN"
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case BriturnProvisionError.connect(let reason): return "connect: \(reason)"
        case BriturnProvisionError.notConnected: return "not connected"
        case BriturnProvisionError.writeFailed(let reason): return "write failed: \(reason)"
        case BriturnProvisionError.timeout(let command): return "no reply to cmd \(command)"
        case BriturnProvisionError.disconnected: return "disconnected"
        case is CancellationError: return "cancelled"
        default: return "error"
        }
    }

    public static func describe(_ state: BriturnBindState?) -> String {
        switch state {
        case .bound?: return "bound"
        case .unbound?: return "not bound"
        case .unknown(let shape)?: return "unknown (\(shape))"
        case nil: return "-"
        }
    }
}
