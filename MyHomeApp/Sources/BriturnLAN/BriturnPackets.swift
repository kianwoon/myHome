import Foundation

/// Packet builders and parsers, byte-for-byte the bridge.py ones.
public enum BriturnPackets {
    /// Sum of the bytes modulo 256 (`_briturn_checksum`).
    public static func checksum(_ cmd: [UInt8]) -> UInt8 {
        UInt8(truncatingIfNeeded: cmd.reduce(0) { $0 &+ Int($1) })
    }

    static func sealed(_ cmd: [UInt8]) -> [UInt8] { cmd + [checksum(cmd)] }

    /// Python `int(x)` on a float, clamped to a range safe for Swift's `Int`.
    static func truncated(_ value: Double) -> Int {
        let bound = 1.0e9
        return Int(min(max(value, -bound), bound))
    }

    static func clamp(_ value: Int, _ upper: Int) -> Int { min(max(value, 0), upper) }

    /// One colour channel (or the white byte) clamped to 0...channelMax.
    static func channel(_ value: Int) -> Int { clamp(value, BriturnWire.channelMax) }

    /// Firmware >= 10 follows the mobile app's "3B" command family.
    public static func isNewProtocol(firmware: Int) -> Bool {
        firmware >= BriturnWire.newFirmwareMin
    }

    /// Firmware >= 10 `3B 23|24 00*10 cs`, else legacy `71 23|24`.
    public static func power(on: Bool, firmware: Int) -> [UInt8] {
        guard isNewProtocol(firmware: firmware) else {
            return on ? BriturnWire.legacyOn : BriturnWire.legacyOff
        }
        let opcode = on ? BriturnWire.newPowerOn : BriturnWire.newPowerOff
        return sealed([BriturnWire.newHead, opcode]
            + [UInt8](repeating: 0, count: BriturnWire.newPayloadLength - 2))
    }

    /// Colour packet. Firmware >= 10: `3B A1 hue/2 sat val ..`, val scaled by `pct`
    /// (nil = 100). Legacy: pure colour `31 r g b 00 F0 AA` (`pct` ignored).
    public static func hsv(r: Int, g: Int, b: Int, pct: Double?, firmware: Int) -> [UInt8] {
        let red = channel(r), green = channel(g), blue = channel(b)
        guard isNewProtocol(firmware: firmware) else {
            return legacyColour(r: red, g: green, b: blue, white: 0)
        }
        let top = Double(BriturnWire.percentMax)
        let scale = pct.map { min(max($0, 0), top) } ?? top
        let full = Double(BriturnWire.channelMax)
        let (h, s, v) = rgbToHSV(Double(red) / full, Double(green) / full, Double(blue) / full)
        let hue = min(truncated(h * 360 / 2 + 0.5), BriturnWire.hueMax)
        let sat = min(truncated(s * top + 0.5), BriturnWire.percentMax)
        let val = min(truncated(v * top * scale / top + 0.5), BriturnWire.percentMax)
        return sealed([BriturnWire.newHead, BriturnWire.newOpHSV, UInt8(hue), UInt8(sat), UInt8(val)]
            + BriturnWire.hsvTail)
    }

    /// Legacy `31 r g b w F0 AA`; 0xF0 always applies the white byte.
    public static func legacyColour(r: Int, g: Int, b: Int, white: Int) -> [UInt8] {
        [BriturnWire.legacyColourHead, UInt8(channel(r)), UInt8(channel(g)),
         UInt8(channel(b)), UInt8(channel(white)),
         BriturnWire.legacyColourApplyWhite, BriturnWire.legacyColourTail]
    }

    /// Firmware >= 10 brightness `3B 01 00 00 v 00 v ..`.
    public static func brightness(pct: Double) -> [UInt8] {
        let v = UInt8(clamp(truncated(pct + 0.5), BriturnWire.percentMax))
        return sealed([BriturnWire.newHead, BriturnWire.newOpBrightness, 0x00, 0x00, v, 0x00, v]
            + [UInt8](repeating: 0, count: BriturnWire.newPayloadLength - 7))
    }

    /// White / colour-temperature packet (0 = warm .. 100 = cool), brightness 0-100.
    public static func cct(_ cct: Int, brightness: Int) -> [UInt8] {
        sealed(BriturnWire.cctHead + [UInt8(clamp(cct, BriturnWire.cctMax)),
                                      UInt8(clamp(brightness, BriturnWire.cctMax))]
            + BriturnWire.cctTail)
    }

    /// Clock sync (`10 yy mm dd hh mm ss wd 00 0F cs`). `weekdayFromMonday` is Python's
    /// `tm_wday` (Mon = 0); the bulb byte is `(tm_wday + 1) % 7 + 1`.
    public static func setTime(year: Int, month: Int, day: Int, hour: Int, minute: Int,
                               second: Int, weekdayFromMonday: Int) -> [UInt8] {
        let weekday = (weekdayFromMonday + 1) % 7 + 1
        let fields = [year - 2000, month, day, hour, minute, second, weekday]
        return sealed([BriturnWire.legacySetTimeHead] + fields.map { UInt8(truncatingIfNeeded: $0) }
            + BriturnWire.legacySetTimeTail)
    }

    // MARK: State

    /// Anchor a state frame on the `81 5F` preamble (the bulb may prepend an ack stream).
    public static func stateFrame(in reply: [UInt8]) -> [UInt8]? {
        let preamble = BriturnWire.framePreamble
        guard reply.count >= preamble.count else { return nil }
        var offset = reply.count - preamble.count
        while offset >= 0 {
            if Array(reply[offset..<offset + preamble.count]) == preamble {
                return reply.count - offset >= BriturnWire.frameLength ? Array(reply[offset...]) : nil
            }
            offset -= 1
        }
        return nil
    }

    /// `handle_briturnstatus` parsing: short reply and missing frame are distinct errors.
    public static func parseStatus(reply: [UInt8]?) throws -> BriturnStatus {
        guard let reply = reply, reply.count >= BriturnWire.frameLength else {
            throw BriturnLANError("no or short reply from device")
        }
        guard let frame = stateFrame(in: reply) else {
            throw BriturnLANError("unrecognized state frame")
        }
        return status(frame: frame)
    }

    static func status(frame: [UInt8]) -> BriturnStatus {
        BriturnStatus(
            on: frame[2] == BriturnWire.powerOnByte, rawPower: Int(frame[2]), mode: Int(frame[3]),
            w: Int(frame[BriturnWire.frameWarmIndex]), cool: Int(frame[BriturnWire.frameCoolIndex]),
            firmware: Int(frame[BriturnWire.frameFirmwareIndex]),
            r: Int(frame[6]), g: Int(frame[7]), b: Int(frame[8]))
    }

    /// (r, g, b, cct 0-100 from the warm/cool bytes, 0 when both are zero).
    static func colourState(frame: [UInt8]) -> (r: Int, g: Int, b: Int, cct: Int) {
        let warm = Int(frame[BriturnWire.frameWarmIndex]), cool = Int(frame[BriturnWire.frameCoolIndex])
        let total = warm + cool
        let cct = total > 0 ? truncated(Double(cool * BriturnWire.cctMax) / Double(total) + 0.5) : 0
        return (Int(frame[6]), Int(frame[7]), Int(frame[8]), cct)
    }

    // MARK: Discovery

    public static func normalizeMAC(_ mac: String) -> String {
        String(mac.lowercased().filter { ("0"..."9").contains($0) || ("a"..."f").contains($0) })
    }

    /// Python `str.strip()` on ASCII text.
    private static func stripped(_ text: Substring) -> String {
        let space: Set<UInt8> = [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x1C, 0x1D, 0x1E, 0x1F, 0x20]
        var bytes = Array(text.utf8)
        while let last = bytes.last, space.contains(last) { bytes.removeLast() }
        while let first = bytes.first, space.contains(first) { bytes.removeFirst() }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func isDottedQuad(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy {
            (1...3).contains($0.count) && $0.utf8.allSatisfy { (0x30...0x39).contains($0) }
        }
    }

    /// `briturn_parse_reply`: `ip,mac,module` ASCII; nil when malformed.
    public static func parseDiscoveryReply(_ payload: [UInt8]) -> BriturnDiscovered? {
        guard payload.allSatisfy({ $0 < 0x80 }) else { return nil }
        let text = stripped(Substring(String(decoding: payload, as: UTF8.self)))
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }
        let ip = stripped(parts[0])
        let mac = normalizeMAC(String(parts[1]))
        let module = stripped(parts[2])
        guard isDottedQuad(ip), mac.count == 12, !module.isEmpty else { return nil }
        return BriturnDiscovered(id: BriturnWire.idPrefix + mac, mac: mac, ip: ip, version: module)
    }

    // MARK: colorsys

    /// Python `colorsys.rgb_to_hsv`.
    static func rgbToHSV(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let maxc = max(r, g, b), minc = min(r, g, b)
        if minc == maxc { return (0, 0, maxc) }
        let span = maxc - minc
        let s = span / maxc
        let rc = (maxc - r) / span, gc = (maxc - g) / span, bc = (maxc - b) / span
        var h: Double
        if r == maxc {
            h = bc - gc
        } else if g == maxc {
            h = 2.0 + rc - bc
        } else {
            h = 4.0 + gc - rc
        }
        h = fmod(h / 6.0, 1.0)
        if h < 0 { h += 1.0 }
        return (h, s, maxc)
    }
}
