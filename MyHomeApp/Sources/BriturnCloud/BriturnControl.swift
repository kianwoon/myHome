import Foundation

/// Value ranges the Briturn control API accepts. `BriturnCloudPackets` clamps
/// brightness and cct to `percent`; colour channels are bytes.
public enum BriturnControlRange {
    /// Brightness percent, and colour temperature (0 = warm, 100 = cool).
    public static let percent = 0...100
    public static let cct = percent
    /// Largest value of one colour channel.
    public static let channelMax = 255
    /// Function names the cloud reports for a light's capabilities.
    public static let colourFunction = "RGB"
    public static let whiteFunction = "CCT"
}

extension BriturnState {
    /// Brightness percent the channels encode: the peak colour channel, or the
    /// combined white level when rgb is all zero (white mode). Nil when every channel is zero: a
    /// Bluetooth advert can carry the power alone, so that is "not reported", not 0%.
    public var brightnessPercent: Int? {
        let peak = max(r, g, b)
        let level = peak > 0 ? peak : whiteLevel
        guard level > 0 else { return nil }
        let span = BriturnControlRange.percent
        let percent = Double(level) * Double(span.upperBound) / Double(BriturnControlRange.channelMax)
        return min(span.upperBound, max(span.lowerBound, Int(percent.rounded())))
    }

    /// Colour temperature estimated from the warm and cool channels, in
    /// `BriturnControlRange.cct`; nil when neither white channel is lit.
    public var cctPercent: Int? {
        guard w + cool > 0 else { return nil }
        let span = BriturnControlRange.cct
        let fraction = Double(cool) / Double(w + cool)
        return span.lowerBound + Int((fraction * Double(span.upperBound - span.lowerBound)).rounded())
    }

    /// True when the light shows a colour (rgb not all zero).
    public var hasColour: Bool { r > 0 || g > 0 || b > 0 }
}

/// Hue-wheel maths shared by the iOS colour wheel: hue is the turn fraction
/// 0..<1 (clockwise from the wheel's 3 o'clock), saturation 0...1, value 1.
public enum BriturnColour {
    public typealias RGB = (red: Int, green: Int, blue: Int)

    /// Full-value colour for a hue and saturation.
    public static func rgb(hue: Double, saturation: Double) -> RGB {
        let h = (hue - hue.rounded(.down)) * 6
        let s = min(1, max(0, saturation))
        let sector = Int(h) % 6
        let f = h - Double(Int(h))
        let p = 1 - s, q = 1 - s * f, t = 1 - s * (1 - f)
        let channels: (Double, Double, Double)
        switch sector {
        case 0: channels = (1, t, p)
        case 1: channels = (q, 1, p)
        case 2: channels = (p, 1, t)
        case 3: channels = (p, q, 1)
        case 4: channels = (t, p, 1)
        default: channels = (1, p, q)
        }
        func byte(_ v: Double) -> Int { Int((v * Double(BriturnControlRange.channelMax)).rounded()) }
        return (byte(channels.0), byte(channels.1), byte(channels.2))
    }

    /// Hue and saturation of a colour (value ignored); hue is 0 when grey.
    public static func hueSaturation(red: Int, green: Int, blue: Int) -> (hue: Double, saturation: Double) {
        let c = [red, green, blue].map { Double($0) / Double(BriturnControlRange.channelMax) }
        let high = c.max() ?? 0, low = c.min() ?? 0, delta = high - low
        guard delta > 0 else { return (0, 0) }
        var sector: Double
        if high == c[0] { sector = ((c[1] - c[2]) / delta).truncatingRemainder(dividingBy: 6) }
        else if high == c[1] { sector = (c[2] - c[0]) / delta + 2 }
        else { sector = (c[0] - c[1]) / delta + 4 }
        if sector < 0 { sector += 6 }
        return (sector / 6, delta / high)
    }

    /// Hue and saturation for a touch at (dx, dy) from the wheel centre of the
    /// given radius: angle clockwise from 3 o'clock, distance as saturation.
    public static func hueSaturation(dx: Double, dy: Double, radius: Double) -> (hue: Double, saturation: Double) {
        var turns = atan2(dy, dx) / (2 * .pi)
        if turns < 0 { turns += 1 }
        let distance = (dx * dx + dy * dy).squareRoot()
        return (turns, radius > 0 ? min(1, distance / radius) : 0)
    }
}
