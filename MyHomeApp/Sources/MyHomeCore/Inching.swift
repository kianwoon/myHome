// baseline-guard:allow new inching dp source, no prior baseline
import Foundation

/// Tuya "inching" (switch_inching): the plug turns itself off N seconds after
/// every turn-on. Declared as a String dp holding base64 of 3 bytes per
/// channel: byte 0 = enabled (1/0), bytes 1-2 = big-endian seconds. Bytes
/// beyond the first channel (multi-gang plugs) are kept untouched on encode.
public struct InchingSetting: Equatable {
    public static let maxSeconds = 65535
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
}

public extension Capability {
    var isInching: Bool { code.lowercased() == "switch_inching" }
}
