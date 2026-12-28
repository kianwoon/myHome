import Foundation

/// A schedule entry the caller wants stored (bridge `timers[]` item). An entry
/// with no valid time or days is an empty slot.
public struct BriturnTimerEntry: Equatable, Sendable {
    public var time: String?
    public var days: [String]?
    public var action: String?
    public var r: Int?
    public var g: Int?
    public var b: Int?

    public init(time: String? = nil, days: [String]? = nil, action: String? = nil,
                r: Int? = nil, g: Int? = nil, b: Int? = nil) {
        self.time = time
        self.days = days
        self.action = action
        self.r = r
        self.g = g
        self.b = b
    }
}

/// One on-bulb timer slot as read back. Empty slots carry only `active == false`.
public struct BriturnTimerSlot: Equatable, Sendable {
    public var active: Bool
    public var paused: Bool?
    public var time: String?
    public var days: [String]
    public var action: String?
    public var r: Int?
    public var g: Int?
    public var b: Int?

    public init(active: Bool, paused: Bool?, time: String?, days: [String], action: String?,
                r: Int?, g: Int?, b: Int?) {
        self.active = active
        self.paused = paused
        self.time = time
        self.days = days
        self.action = action
        self.r = r
        self.g = g
        self.b = b
    }

    static let empty = BriturnTimerSlot(active: false, paused: nil, time: nil, days: [],
                                        action: nil, r: nil, g: nil, b: nil)
}

public enum BriturnTimerFormat: String, Sendable {
    /// Firmware >= 10 "E0" table.
    case e0
    /// Firmware < 10 14-byte slots.
    case legacy
}

public struct BriturnTimersResult: Equatable, Sendable {
    public let timers: [BriturnTimerSlot]
    public let format: BriturnTimerFormat
    /// True when a save would destroy slots this client cannot re-encode.
    public let readonly: Bool

    public init(timers: [BriturnTimerSlot], format: BriturnTimerFormat, readonly: Bool) {
        self.timers = timers
        self.format = format
        self.readonly = readonly
    }
}

/// Timer slot parse/encode (`_briturn_parse_e0_timers`, `_briturn_e0_slot_frame`, legacy slots).
public enum BriturnTimers {
    /// `HH:MM` with HH 00-23 and MM 00-59, else nil.
    static func parseClock(_ text: String?) -> (hour: Int, minute: Int)? {
        guard let text = text else { return nil }
        let bytes = Array(text.utf8)
        guard bytes.count == 5, bytes[2] == 0x3A,
              [0, 1, 3, 4].allSatisfy({ (0x30...0x39).contains(bytes[$0]) }) else { return nil }
        let hour = Int(bytes[0] - 0x30) * 10 + Int(bytes[1] - 0x30)
        let minute = Int(bytes[3] - 0x30) * 10 + Int(bytes[4] - 0x30)
        return (0...23).contains(hour) && (0...59).contains(minute) ? (hour, minute) : nil
    }

    static func dayMask(_ days: [String]) -> UInt8 {
        days.reduce(UInt8(0)) { mask, day in
            mask | (BriturnWire.dayMasks.first { $0.name == day.lowercased() }?.mask ?? 0)
        }
    }

    static func dayNames(_ mask: UInt8) -> [String] {
        BriturnWire.dayMasks.filter { mask & $0.mask != 0 }.map { $0.name }
    }

    /// A slot's day names as weekday indexes, Monday = 0.
    public static func weekdays(_ names: [String]) -> Set<Int> {
        Set(names.compactMap { name in BriturnWire.dayMasks.firstIndex { $0.name == name.lowercased() } })
    }

    static func hasUnsupported(_ slots: [BriturnTimerSlot]) -> Bool {
        slots.contains { $0.paused == true || ($0.active && $0.action == "other") }
    }

    // MARK: E0

    /// Parse an `E0 06` table; nil while incomplete or not an E0 reply.
    public static func parseE0(_ buf: [UInt8]) -> [BriturnTimerSlot]? {
        guard buf.count >= BriturnWire.e0TableHead,
              Array(buf[0..<2]) == BriturnWire.e0Query else { return nil }
        var pos = BriturnWire.e0TableHead
        var slots: [BriturnTimerSlot] = []
        for _ in 0..<BriturnWire.timerCount {
            guard buf.count - pos >= BriturnWire.e0RecordHead else { return nil }
            let head = Array(buf[pos..<pos + BriturnWire.e0RecordHead])
            let flag = head[1], hour = Int(head[2]), minute = Int(head[3])
            let actionLength = Int(head[6])
            let actionStart = pos + BriturnWire.e0RecordHead
            guard buf.count - actionStart >= actionLength else { return nil }
            let action = Array(buf[actionStart..<actionStart + actionLength])
            pos = actionStart + actionLength
            if flag == 0 || hour > 23 || minute > 59 {
                slots.append(.empty)
                continue
            }
            var kind = "other"
            if action.count > BriturnWire.e0ActionOpcodeIndex {
                let opcode = action[BriturnWire.e0ActionOpcodeIndex]
                if opcode == BriturnWire.newPowerOn {
                    kind = "on"
                } else if opcode == BriturnWire.newPowerOff {
                    kind = "off"
                }
            }
            let enabled = flag == BriturnWire.e0Enabled
            slots.append(BriturnTimerSlot(
                active: enabled, paused: !enabled,
                time: String(format: "%02d:%02d", hour, minute),
                days: dayNames(head[5]), action: kind, r: 0, g: 0, b: 0))
        }
        return slots
    }

    /// One `E0 05` slot frame (`index` 1-based). An entry that is missing, has a bad time
    /// or matches no day is an empty slot. Throws for an action E0 cannot store.
    public static func e0SlotFrame(index: Int, entry: BriturnTimerEntry?) throws -> [UInt8] {
        let head = BriturnWire.e0Set + [UInt8(truncatingIfNeeded: index)]
        let empty = head + [UInt8](repeating: 0, count: 6)
        guard let entry = entry, let clock = parseClock(entry.time) else { return empty }
        let mask = dayMask(entry.days ?? [])
        guard mask != 0 else { return empty }
        let opcode: UInt8
        switch (entry.action ?? "on").lowercased() {
        case "on": opcode = BriturnWire.newPowerOn
        case "off": opcode = BriturnWire.newPowerOff
        default: throw BriturnLANError("this light's schedule format only supports turn on / turn off")
        }
        var body = BriturnWire.e0ActionHead + [opcode]
        body += [UInt8](repeating: 0, count: BriturnWire.e0ActionLength - body.count)
        return head + [BriturnWire.e0Enabled, UInt8(clock.hour), UInt8(clock.minute), 0, mask,
                       UInt8(body.count)] + body
    }

    /// The six frames a write sends (entries beyond six are ignored, missing ones empty).
    public static func e0WriteFrames(_ entries: [BriturnTimerEntry]) throws -> [[UInt8]] {
        try (0..<BriturnWire.timerCount).map {
            try e0SlotFrame(index: $0 + 1, entry: $0 < entries.count ? entries[$0] : nil)
        }
    }

    // MARK: Legacy

    /// One 14-byte slot (`_briturn_timer_slot`).
    public static func legacySlot(_ entry: BriturnTimerEntry?) -> [UInt8] {
        var slot = [UInt8](repeating: 0, count: BriturnWire.legacyTimerLength)
        slot[0] = BriturnWire.legacySlotInactive
        guard let entry = entry, let clock = parseClock(entry.time) else { return slot }
        var mask: UInt8 = 0
        if let days = entry.days, !days.isEmpty {
            mask = dayMask(days)
            if mask == 0 { return slot }  // explicit days that matched nothing: skip
        }
        slot[0] = BriturnWire.legacySlotActive
        slot[4] = UInt8(clock.hour)
        slot[5] = UInt8(clock.minute)
        slot[7] = mask
        if (entry.action ?? "on").lowercased() == "off" {
            slot[13] = BriturnWire.legacySlotInactive
            return slot
        }
        slot[13] = BriturnWire.legacySlotActive
        if let r = entry.r, let g = entry.g, let b = entry.b {
            slot[8] = BriturnWire.legacySlotColour
            slot[9] = UInt8(BriturnPackets.channel(r))
            slot[10] = UInt8(BriturnPackets.channel(g))
            slot[11] = UInt8(BriturnPackets.channel(b))
        }
        return slot
    }

    /// The `0x21` table write: six slots (missing ones all-zero) + `00 F0` + checksum.
    public static func legacyWrite(_ entries: [BriturnTimerEntry]) -> [UInt8] {
        var cmd: [UInt8] = [BriturnWire.legacyWriteHead]
        for number in 0..<BriturnWire.timerCount {
            cmd += number < entries.count
                ? legacySlot(entries[number])
                : [UInt8](repeating: 0, count: BriturnWire.legacyTimerLength)
        }
        return BriturnPackets.sealed(cmd + BriturnWire.legacyWriteTail)
    }

    /// Parse the 88-byte legacy reply; nil when short.
    public static func parseLegacy(_ buf: [UInt8]) -> [BriturnTimerSlot]? {
        let length = BriturnWire.legacyTimerLength
        guard buf.count >= 2 + BriturnWire.timerCount * length else { return nil }
        return (0..<BriturnWire.timerCount).map { number in
            let s = Array(buf[(2 + number * length)..<(2 + (number + 1) * length)])
            let active = s[0] == BriturnWire.legacySlotActive
            if !active && s[4] == 0 && s[5] == 0 { return .empty }
            let action = s[13] == BriturnWire.legacySlotInactive
                ? "off" : (s[8] == BriturnWire.legacySlotColour ? "colour" : "on")
            return BriturnTimerSlot(
                active: active, paused: nil, time: String(format: "%02d:%02d", Int(s[4]), Int(s[5])),
                days: dayNames(s[7]), action: action, r: Int(s[9]), g: Int(s[10]), b: Int(s[11]))
        }
    }
}
