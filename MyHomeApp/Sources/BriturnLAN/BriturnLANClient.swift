import Foundation

/// Zengge/Briturn LAN client: UDP discovery, TCP control, timers, group fan-out.
/// Every tunable comes from `BriturnLANConfig`; sockets are opened per exchange,
/// as bridge.py does, because the bulbs serve very few TCP clients at once.
public actor BriturnLANClient {
    let config: BriturnLANConfig
    /// Firmware byte per bulb ip, filled by every state read (bridge `_briturn_fw_cache`).
    private var firmwareCache: [String: Int] = [:]
    /// The last timer job queued for each bulb ip.
    private var timerChanges: [String: Task<Void, Never>] = [:]

    public init(config: BriturnLANConfig) {
        self.config = config
    }

    // MARK: Discovery

    /// Broadcast the probe and collect replies for the configured window. Replies may
    /// repeat or carry a stale ip: the last one per id wins, in first-seen order.
    public func discover() async -> [BriturnDiscovered] {
        let config = self.config
        let replies = await runBlocking { () -> [BriturnDiscovered] in
            var found: [BriturnDiscovered] = []
            BriturnSockets.discover(config: config) { payload in
                guard let reply = BriturnPackets.parseDiscoveryReply(payload) else { return true }
                if let index = found.firstIndex(where: { $0.id == reply.id }) {
                    found[index] = reply
                } else {
                    found.append(reply)
                }
                return true
            }
            return found
        }
        return replies
    }

    /// Whether the light `id` itself answers at `ip`; ends as soon as it does.
    func answers(id: String, ip: String) async -> Bool {
        var direct = config
        direct.broadcastAddresses = [ip]
        let asked = direct
        return await runBlocking { () -> Bool in
            var answered = false
            BriturnSockets.discover(config: asked) { payload in
                let reply = BriturnPackets.parseDiscoveryReply(payload)
                answered = reply?.id == id && reply?.ip == ip
                return !answered
            }
            return answered
        }
    }

    // MARK: One timer job at a time

    /// Runs `work` after every timer job queued earlier for the same bulb. A change reads the table, writes and
    /// reads it back, so two at once would undo each other, and a read halfway would show what is put back later.
    /// Never call it from inside `work`: that waits for itself.
    func serially<T: Sendable>(ip: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let earlier = timerChanges[ip]
        let change = Task { () async throws -> T in
            await earlier?.value
            return try await work()
        }
        timerChanges[ip] = Task { _ = try? await change.value }
        return try await change.value
    }

    // MARK: TCP exchange

    /// One TCP exchange (`_briturn_exchange`): nil when every attempt failed, empty
    /// when no reply was wanted or the bulb closed without one.
    func exchange(ip: String, send: [UInt8], expectReply: Bool = true,
                  attempts: Int? = nil, timeout: TimeInterval? = nil) async -> [UInt8]? {
        let config = self.config
        let tries = attempts ?? config.exchangeAttempts
        let limit = timeout ?? config.exchangeTimeout
        return await runBlocking { () -> [UInt8]? in
            for _ in 0..<max(tries, 0) {
                guard let fd = BriturnSockets.connect(host: ip, port: config.tcpPort, timeout: limit) else { continue }
                defer { close(fd) }
                guard BriturnSockets.sendAll(fd, send, timeout: limit) else { continue }
                if !expectReply { return [] }
                switch BriturnSockets.receive(fd, max: config.stateReceiveBytes, timeout: limit) {
                case .data(let bytes): return bytes
                case .closed: return []
                case .timeout, .failed: continue
                }
            }
            return nil
        }
    }

    // MARK: State

    func note(ip: String, frame: [UInt8]) {
        firmwareCache[ip] = Int(frame[BriturnWire.frameFirmwareIndex])
    }

    /// Query one bulb's state (`briturnstatus`). Throws with bridge.py's error text.
    public func state(ip: String) async throws -> BriturnStatus {
        let reply = await exchange(ip: ip, send: BriturnWire.query)
        let status = try BriturnPackets.parseStatus(reply: reply)
        firmwareCache[ip] = status.firmware
        return status
    }

    /// Firmware: cache first, else one quick state read. 0 (legacy commands) when
    /// unknown, so control is never delayed or broken by a failed read.
    func firmware(ip: String) async -> Int {
        if let cached = firmwareCache[ip] { return cached }
        let reply = await exchange(ip: ip, send: BriturnWire.query,
                                   attempts: config.firmwareReadAttempts,
                                   timeout: config.firmwareReadTimeout)
        guard let reply = reply, let frame = BriturnPackets.stateFrame(in: reply) else { return 0 }
        note(ip: ip, frame: frame)
        return Int(frame[BriturnWire.frameFirmwareIndex])
    }

    /// Current (r, g, b, cct), or nil when unreachable or unparsable.
    func readColourState(ip: String) async -> (r: Int, g: Int, b: Int, cct: Int)? {
        guard let reply = await exchange(ip: ip, send: BriturnWire.query), !reply.isEmpty,
              let frame = BriturnPackets.stateFrame(in: reply) else { return nil }
        note(ip: ip, frame: frame)
        return BriturnPackets.colourState(frame: frame)
    }

    // MARK: Set

    private struct Plan {
        let power: Bool?
        let colour: (r: Int, g: Int, b: Int)?
        let white: Int?
        let cct: Double?
        let brightness: Double?

        var wantPower: Bool { power != nil }
        var wantCct: Bool { cct != nil }
        var wantColour: Bool { colour != nil && !wantCct }
        var wantBrightness: Bool { brightness != nil }
        var isEmpty: Bool { !wantPower && !wantColour && !wantBrightness && !wantCct }
        var needsFirmware: Bool { wantPower || wantColour || (wantBrightness && !wantCct) }
    }

    private func cctPacket(_ plan: Plan) throws -> [UInt8]? {
        guard plan.wantCct, let cct = plan.cct else { return nil }
        let numbers = [cct] + (plan.brightness.map { [$0] } ?? [])
        guard numbers.allSatisfy({ $0.isFinite }) else {
            throw BriturnLANError("cct and brightness must be numbers 0-100")
        }
        let level = plan.brightness.map(BriturnPackets.truncated) ?? BriturnWire.cctMax
        return BriturnPackets.cct(BriturnPackets.truncated(cct), brightness: level)
    }

    private func percent(_ value: Double) -> Double { min(max(value, 0), Double(BriturnWire.percentMax)) }

    /// Scale a colour so its peak channel is `pct` percent, keeping hue.
    private func scaled(_ c: (r: Int, g: Int, b: Int), pct: Double) -> (Int, Int, Int) {
        let factor = (pct * Double(BriturnWire.channelMax) / Double(BriturnWire.percentMax)) / Double(max(c.r, c.g, c.b, 1))
        func channel(_ v: Int) -> Int { min(BriturnPackets.truncated(Double(v) * factor + 0.5), BriturnWire.channelMax) }
        return (channel(c.r), channel(c.g), channel(c.b))
    }

    /// Set power, colour, white or brightness on one bulb. Sends the minimal packet
    /// set for the requested fields, then reads the state back after `readbackDelay`.
    /// `rgb` is ignored when `cct` is given. Brightness-only on legacy firmware
    /// scales the bulb's current colour (one extra state read).
    public func set(ip: String, on: Bool? = nil, rgb: (r: Int, g: Int, b: Int)? = nil,
                    cct: Double? = nil, brightness: Double? = nil,
                    white: Int? = nil) async throws -> BriturnSetResult {
        let plan = Plan(power: on, colour: rgb, white: white, cct: cct, brightness: brightness)
        guard !plan.isEmpty else {
            throw BriturnLANError("nothing to set: pass 'on', r/g/b, cct and/or brightness")
        }
        let white = plan.white.map(BriturnPackets.channel)
        let cctBytes = try cctPacket(plan)
        let fw = plan.needsFirmware ? await firmware(ip: ip) : 0
        let modern = BriturnPackets.isNewProtocol(firmware: fw)
        var colourPacket = cctBytes
        if cctBytes == nil && (plan.wantColour || plan.wantBrightness) {
            var pct: Double?
            if let value = plan.brightness {
                guard value.isFinite else { throw BriturnLANError("brightness must be 0-100") }
                pct = percent(value)
            }
            var colour = plan.colour.map { (BriturnPackets.channel($0.r), BriturnPackets.channel($0.g),
                                           BriturnPackets.channel($0.b)) } ?? (0, 0, 0)
            if modern && !(plan.wantColour && white != nil) {
                colourPacket = plan.wantColour
                    ? BriturnPackets.hsv(r: colour.0, g: colour.1, b: colour.2, pct: pct, firmware: fw)
                    : BriturnPackets.brightness(pct: pct ?? 0)
            } else if !plan.wantColour {
                guard let base = await readColourState(ip: ip) else {
                    throw BriturnLANError("device unreachable for brightness read")
                }
                colour = (base.r, base.g, base.b)
                if let pct = pct {
                    if colour == (0, 0, 0) {
                        // White mode: scale the white output, keeping the warm/cool balance.
                        colourPacket = BriturnPackets.cct(base.cct, brightness: BriturnPackets.truncated(pct + 0.5))
                    } else {
                        colour = scaled((colour.0, colour.1, colour.2), pct: pct)
                    }
                }
            }
            if colourPacket == nil {
                // A colour set means PURE colour: the white channel is driven to 0 unless asked.
                colourPacket = BriturnPackets.legacyColour(r: colour.0, g: colour.1, b: colour.2, white: white ?? 0)
            }
        }

        var sent = 0
        if let on = on {
            let packet = BriturnPackets.power(on: on, firmware: fw)
            guard await exchange(ip: ip, send: packet, expectReply: false) != nil else {
                throw BriturnLANError("power command failed")
            }
            sent += 1
        }
        if let packet = colourPacket {
            guard await exchange(ip: ip, send: packet, expectReply: false) != nil else {
                throw BriturnLANError("color command failed")
            }
            sent += 1
        }
        await pause(config.readbackDelay)
        do {
            return BriturnSetResult(packets: sent, status: try await state(ip: ip), statusError: nil)
        } catch {
            return BriturnSetResult(packets: sent, status: nil, statusError: (error as? BriturnLANError)?.message)
        }
    }

    // MARK: Group packets

    /// Per-member packets for a group set (`handle_briturnsetgroup`). Differs from the
    /// single set: explicit colour is the base for brightness scaling on legacy
    /// firmware, and a failed base read fails the member (nil).
    private func groupPackets(ip: String, plan: Plan, cctBytes: [UInt8]?) async -> [[UInt8]]? {
        var packets: [[UInt8]] = []
        let white = plan.white.map(BriturnPackets.channel)
        let fw = plan.needsFirmware ? await firmware(ip: ip) : 0
        if let on = plan.power { packets.append(BriturnPackets.power(on: on, firmware: fw)) }
        let wantsColourOrBrightness = plan.wantColour || plan.wantBrightness
        if let cctBytes = cctBytes {
            packets.append(cctBytes)
        } else if BriturnPackets.isNewProtocol(firmware: fw) && wantsColourOrBrightness
                    && !(plan.wantColour && white != nil) {
            guard plan.brightness?.isFinite ?? true else { return nil }
            let pct = plan.brightness.map(percent)
            if let c = plan.colour, plan.wantColour {
                packets.append(BriturnPackets.hsv(r: c.r, g: c.g, b: c.b, pct: pct, firmware: fw))
            } else {
                packets.append(BriturnPackets.brightness(pct: pct ?? 0))
            }
        } else if wantsColourOrBrightness {
            var base: (r: Int, g: Int, b: Int, cct: Int?)
            if let c = plan.colour, plan.wantColour {
                base = (BriturnPackets.channel(c.r), BriturnPackets.channel(c.g), BriturnPackets.channel(c.b), nil)
            } else if let read = await readColourState(ip: ip) {
                base = (read.r, read.g, read.b, read.cct)
            } else {
                return nil
            }
            if let value = plan.brightness {
                guard value.isFinite else { return nil }
                let pct = percent(value)
                if base.r == 0 && base.g == 0 && base.b == 0 {
                    packets.append(BriturnPackets.cct(base.cct ?? 0, brightness: BriturnPackets.truncated(pct + 0.5)))
                    return packets
                }
                let out = scaled((base.r, base.g, base.b), pct: pct)
                (base.r, base.g, base.b) = out
            }
            packets.append(BriturnPackets.legacyColour(r: base.r, g: base.g, b: base.b, white: white ?? 0))
        }
        return packets
    }

    /// Send the same set to every member concurrently (chunked, one retry pass for the
    /// failures). Returns member id -> success; an offline member never aborts the group.
    public func setGroup(members: [BriturnGroupMember], on: Bool? = nil,
                         rgb: (r: Int, g: Int, b: Int)? = nil, cct: Double? = nil,
                         brightness: Double? = nil, white: Int? = nil) async throws -> [String: Bool] {
        let plan = Plan(power: on, colour: rgb, white: white, cct: cct, brightness: brightness)
        guard !plan.isEmpty else {
            throw BriturnLANError("nothing to set: pass 'on', r/g/b, cct and/or brightness")
        }
        let cctBytes = try cctPacket(plan)
        return await fanOut(members: members, retryFailed: true) { member in
            guard let packets = await self.groupPackets(ip: member.ip, plan: plan, cctBytes: cctBytes) else {
                return false
            }
            for packet in packets {
                if await self.exchange(ip: member.ip, send: packet, expectReply: false) == nil { return false }
            }
            return true
        }
    }

    /// Run `work` over the members in chunks of `groupChunkSize`, concurrently within a
    /// chunk, optionally retrying the failures once after `groupRetryDelay`.
    public func fanOut(members: [BriturnGroupMember], retryFailed: Bool,
                       work: @escaping @Sendable (BriturnGroupMember) async -> Bool) async -> [String: Bool] {
        var results: [String: Bool] = [:]
        func pass(_ list: [BriturnGroupMember]) async {
            let size = max(config.groupChunkSize, 1)
            for start in stride(from: 0, to: list.count, by: size) {
                let chunk = Array(list[start..<min(start + size, list.count)])
                await withTaskGroup(of: (String, Bool).self) { group in
                    for member in chunk { group.addTask { (member.id, await work(member)) } }
                    for await (id, ok) in group { results[id] = ok }
                }
            }
        }
        await pass(members)
        let failed = members.filter { results[$0.id] != true }
        if retryFailed && !failed.isEmpty {
            await pause(config.groupRetryDelay)
            await pass(failed)
        }
        for member in members where results[member.id] == nil { results[member.id] = false }
        return results
    }
}
