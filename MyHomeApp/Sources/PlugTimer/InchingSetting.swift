import Foundation

/// Tuya "inching" (switch_inching): the plug turns itself off N seconds after
/// every turn-on. Declared as a String dp holding base64 of 3 bytes per
/// channel: byte 0 = enabled (1/0), bytes 1-2 = big-endian seconds. Bytes
/// beyond the first channel (multi-gang plugs) are kept untouched on encode.
public struct InchingSetting: Equatable, Sendable {
    /// The most two bytes of seconds can hold.
    public static let maxSeconds = Int(UInt16.max)
    private static let channelBytes = 3

    public var enabled: Bool
    public var seconds: Int
    /// Bytes after the first channel, preserved verbatim.
    private let trailing: [UInt8]

    public init(enabled: Bool, seconds: Int) {
        self.enabled = enabled
        self.seconds = seconds
        trailing = []
    }

    public init?(base64: String) {
        guard let data = Data(base64Encoded: base64), data.count >= Self.channelBytes else { return nil }
        let bytes = [UInt8](data)
        enabled = bytes[0] != 0
        seconds = Int(bytes[1]) << 8 | Int(bytes[2])
        trailing = Array(bytes.dropFirst(Self.channelBytes))
    }

    public var base64: String {
        let clamped = min(max(seconds, 0), Self.maxSeconds)
        let head: [UInt8] = [enabled ? 1 : 0, UInt8(clamped >> 8), UInt8(clamped & 0xFF)]
        return Data(head + trailing).base64EncodedString()
    }

    /// Whether a reported value may be replaced: it was never set, or it is one this type reads. Any
    /// other format is left alone.
    public static func canReplace(_ reported: String) -> Bool {
        reported.isEmpty || InchingSetting(base64: reported) != nil
    }

    /// The setting to send when the switch is flipped: the length the plug holds, or the first quick
    /// choice when it holds none.
    public static func switched(_ current: InchingSetting?, on: Bool) -> InchingSetting {
        var next = current ?? InchingSetting(enabled: on, seconds: 0)
        next.enabled = on
        if next.seconds == 0 { next.seconds = TimerRule.autoOff.presets.first ?? maxSeconds }
        return next
    }

    /// The same setting with another length.
    public func lasting(_ seconds: Int) -> InchingSetting {
        var next = self
        next.seconds = seconds
        return next
    }

    /// Whether a String dp with this code holds an inching setting.
    public static func isInching(code: String) -> Bool { code.lowercased() == "switch_inching" }
}
