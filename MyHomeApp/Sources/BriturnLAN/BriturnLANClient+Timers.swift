import Foundation

/// On-bulb schedules. Firmware >= 10 keeps them in the app's "E0" table; older
/// firmware uses six 14-byte slots. The format is always chosen from the firmware
/// byte, never guessed: a wrong-format read would look like an empty schedule.
extension BriturnLANClient {
    /// Firmware for a schedule command, retried; 0 only when it really can't be read.
    func scheduleFirmware(ip: String) async -> Int {
        let attempts = config.scheduleReadAttempts
        for attempt in 0..<max(attempts, 0) {
            let value = await firmware(ip: ip)
            if value != 0 { return value }
            if attempt + 1 < attempts { await pause(config.scheduleRetryGap) }
        }
        return 0
    }

    /// Collect a timer reply until `complete` parses it, the window ends, or the bulb closes.
    /// Returns what was collected (nil when the connection itself failed).
    private func collect<T: Sendable>(ip: String, query: [UInt8],
                                      parse: @escaping @Sendable ([UInt8]) -> T?) async -> (value: T?, bytes: [UInt8])? {
        let config = self.config
        return await runBlocking { () -> (value: T?, bytes: [UInt8])? in
            guard let fd = BriturnSockets.connect(host: ip, port: config.tcpPort, timeout: config.timerConnectTimeout) else {
                return nil
            }
            defer { close(fd) }
            guard BriturnSockets.sendAll(fd, query, timeout: config.timerConnectTimeout) else { return nil }
            var buffer: [UInt8] = []
            let deadline = Date().addingTimeInterval(config.timerReadWindow)
            while Date() < deadline {
                if let value = parse(buffer) { return (value, buffer) }
                switch BriturnSockets.receive(fd, max: config.timerReceiveBytes, timeout: config.timerReceiveTimeout) {
                case .data(let chunk): buffer += chunk
                case .timeout: continue
                case .closed: return (parse(buffer), buffer)
                case .failed: return nil
                }
            }
            return (parse(buffer), buffer)
        }
    }

    /// E0 table with retries; nil when the bulb never answers cleanly.
    func readE0(ip: String) async -> [BriturnTimerRecord]? {
        let attempts = config.scheduleReadAttempts
        for attempt in 0..<max(attempts, 0) {
            if let result = await collect(ip: ip, query: BriturnWire.e0Query, parse: { BriturnTimerRecord.table($0) }),
               let records = result.value {
                return records
            }
            if attempt + 1 < attempts { await pause(config.scheduleRetryGap) }
        }
        return nil
    }

    /// Whether the light keeps its timers in the E0 table; throws when its firmware can't be read.
    func holdsE0Timers(ip: String) async throws -> Bool {
        let firmware = await scheduleFirmware(ip: ip)
        guard firmware != 0 else {
            throw BriturnLANError("could not read the light's firmware; try Reload")
        }
        return BriturnPackets.isNewProtocol(firmware: firmware)
    }

    /// Read the six timer slots of one bulb, once every change queued for it is done.
    public func timers(ip: String) async throws -> BriturnTimersResult {
        try await serially(ip: ip) { try await self.readTimers(ip: ip) }
    }

    private func readTimers(ip: String) async throws -> BriturnTimersResult {
        if try await holdsE0Timers(ip: ip) {
            guard let records = await readE0(ip: ip) else {
                throw BriturnLANError("light did not answer the schedule read; try Reload")
            }
            return BriturnTimersResult(records: records)
        }
        let expected = 2 + BriturnWire.timerCount * BriturnWire.legacyTimerLength
        let result = await collect(ip: ip, query: BriturnWire.legacyGetTimers) { $0.count >= expected ? $0 : nil }
        guard let bytes = result?.bytes, let slots = BriturnTimers.parseLegacy(bytes) else {
            throw BriturnLANError("no or short timers reply")
        }
        return BriturnTimersResult(timers: slots, format: .legacy, readonly: false)
    }

    /// Replace all six slots, then read them back: the caller sends the full desired list
    /// (at most six) and the `handles` of the read that list was made from. A light that somebody
    /// else changed since is not written. Older firmware has no handles, so there a change made since is not noticed.
    /// `changeTimer` changes one.
    public func setTimers(ip: String, _ entries: [BriturnTimerEntry], replacing handles: [String],
                          now: Date = Date(), calendar: Calendar = .current) async throws -> BriturnTimersResult {
        try await serially(ip: ip) {
            try await self.replaceAll(ip: ip, entries, replacing: handles, now: now, calendar: calendar)
        }
    }

    private func replaceAll(ip: String, _ entries: [BriturnTimerEntry], replacing handles: [String], now: Date,
                            calendar: Calendar) async throws -> BriturnTimersResult {
        guard entries.count <= BriturnWire.timerCount else {
            throw BriturnLANError("timers must be a list of at most 6 entries")
        }
        let firmware = await scheduleFirmware(ip: ip)
        guard firmware != 0 else { throw BriturnLANError("could not determine the light's firmware") }
        if BriturnPackets.isNewProtocol(firmware: firmware) {
            // Never fall back to the legacy table write on a read failure: that would
            // create a second schedule next to the E0 one.
            guard let current = await readE0(ip: ip) else {
                throw BriturnLANError("could not read the current schedule")
            }
            let frames = try BriturnTimers.e0WriteFrames(entries)
            guard Self.isStillOurs(current, read: handles, writing: frames) else {
                throw BriturnLANError("the schedules on this light have changed since they were shown here, so nothing was saved to it; tap Reload to see what it holds now")
            }
            guard !BriturnTimers.hasUnsupported(current.map(BriturnTimers.slot)) else {
                throw BriturnLANError("this light has a scene/colour or paused schedule; edit it in the Briturn app")
            }
            guard await writeFrames(ip: ip, frames) else { throw BriturnLANError("timer write failed") }
        } else {
            let sync = BriturnLANClient.timePacket(now: now, calendar: calendar)
            guard await exchange(ip: ip, send: sync, expectReply: false) != nil else {
                throw BriturnLANError("time sync failed")
            }
            guard await exchange(ip: ip, send: BriturnTimers.legacyWrite(entries), expectReply: false) != nil else {
                throw BriturnLANError("timer write failed")
            }
        }
        await pause(config.timerSettleDelay)
        return try await readTimers(ip: ip)
    }

    /// Whether each slot holds what was read, or already what it is about to get: an earlier try of the same
    /// save may have reached the light, wholly or in part. Anything else was put there by somebody else.
    private static func isStillOurs(_ current: [BriturnTimerRecord], read handles: [String], writing frames: [[UInt8]]) -> Bool {
        guard handles.count == current.count, frames.count == current.count else { return false }
        return current.indices.allSatisfy { current[$0].handle == handles[$0] || current[$0].frame == frames[$0] }
    }

    /// The bulb's clock-sync packet for `now` (schedules fire on the bulb's own RTC).
    static func timePacket(now: Date, calendar: Calendar) -> [UInt8] {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: now)
        // Calendar weekday is Sunday = 1; Python's tm_wday is Monday = 0.
        let fromMonday = ((c.weekday ?? 1) + 5) % 7
        return BriturnPackets.setTime(year: c.year ?? 2000, month: c.month ?? 1, day: c.day ?? 1,
                                      hour: c.hour ?? 0, minute: c.minute ?? 0, second: c.second ?? 0,
                                      weekdayFromMonday: fromMonday)
    }

    /// Send every frame over one connection with `timerFrameGap` between them.
    func writeFrames(ip: String, _ frames: [[UInt8]]) async -> Bool {
        let config = self.config
        return await runBlocking { () -> Bool in
            guard let fd = BriturnSockets.connect(host: ip, port: config.tcpPort, timeout: config.timerConnectTimeout) else {
                return false
            }
            defer { close(fd) }
            for frame in frames {
                guard BriturnSockets.sendAll(fd, frame, timeout: config.timerConnectTimeout) else { return false }
                usleep(UInt32(max(config.timerFrameGap, 0) * 1_000_000))
            }
            return true
        }
    }
}
