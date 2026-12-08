import Foundation

/// Wire-read state of one Zengge/Briturn light; mirrors the bridge's
/// briturnstatus reply. rawPower is kept alongside the on-boolean so
/// firmware variations stay diagnosable instead of silently mis-parsed.
public struct BriturnState: Equatable {
    public let on: Bool
    public let rawPower: Int
    public let mode: Int
    public let r: Int
    public let g: Int
    public let b: Int
    public let w: Int
    /// Cool-white channel (state frame byte 11); 0 when unknown.
    public let cool: Int
    /// Bulb firmware (state frame byte 10); 0 when unknown.
    public let firmware: Int

    /// Combined white output 0-255 (warm + cool), for brightness display.
    public var whiteLevel: Int { min(w + cool, 255) }

    public init(on: Bool, rawPower: Int, mode: Int, r: Int, g: Int, b: Int, w: Int, cool: Int = 0, firmware: Int = 0) {
        self.on = on
        self.rawPower = rawPower
        self.mode = mode
        self.r = r
        self.g = g
        self.b = b
        self.w = w
        self.cool = cool
        self.firmware = firmware
    }

    public var isWhiteMode: Bool {
        // The 2014 state frame reads rgb all-zero when the warm-white
        // element is active — physically lit, but rgb-black. Display and
        // picker logic must treat that as WHITE, not black.
        on && r == 0 && g == 0 && b == 0
    }

    public init?(reply: [String: Any]) {
        guard let on = reply["on"] as? Bool,
              let rawPower = reply["raw_power"] as? Int,
              let mode = reply["mode"] as? Int,
              let r = reply["r"] as? Int,
              let g = reply["g"] as? Int,
              let b = reply["b"] as? Int,
              let w = reply["w"] as? Int
        else { return nil }
        self.on = on
        self.rawPower = rawPower
        self.mode = mode
        self.r = r
        self.g = g
        self.b = b
        self.w = w
        self.cool = reply["cool"] as? Int ?? 0
        self.firmware = reply["firmware"] as? Int ?? 0
    }
}
