// The LEDnetWF transport wrapper for any command id (docs/briturn-add-device.md section 3.2).
// The control path only ever sends cmd 10/11 in one v0 frame; the add-device commands (1..9, 28,
// 30, 31) reuse the same wrapper, in the newer header when the light's advert BLE version asks
// for it, and may need several segments (the Wi-Fi list reply certainly does).

import Foundation

public enum BriturnFrame {
    /// Advert BLE version from which the writer uses the 9-byte (v1) header.
    public static let newHeaderBleVersion = 8
    /// Frame control: bit 6 = more segments follow.
    static let moreSegments: UInt8 = 0x40
    /// Segment field of a single (or last) frame, first-segment index 0 with the "last" bit.
    static let lastSegmentBit: UInt16 = 0x8000
    /// Largest packet per header version (doc section 3.2: min(MTU, 255) for v0, min(MTU, 512) for v1).
    static let maxPacketV0 = 255, maxPacketV1 = 512
    static let v0HeaderSize = 8, v0ContinuationHeaderSize = 5
    static let v1HeaderSize = 9, v1ContinuationHeaderSize = 6

    /// The writer header version for a light: 1 when its advert BLE version asks for it, else 0.
    public static func writeVersion(bleVersion: Int?) -> UInt8 {
        guard let bleVersion else { return 0 }
        return bleVersion >= newHeaderBleVersion ? 1 : 0
    }

    /// Splits one command into the frames to write, each at most `maxPacket` bytes.
    /// v0 single: `[ctrl 0][seq][80 00][total BE2][len+1 (1 byte)][cmd][payload]`.
    /// v1 single: `[ctrl 1][seq][80 00][total BE2][len+1 BE2][cmd][payload]`.
    /// Segmented: first `[ctrl|40][seq][00 00][total BE2][seglen+1][cmd][data]`, later
    /// `[ctrl|40][seq][idx BE2][len][data]` with 0x8000 on the last index. Whether the "more" bit
    /// stays set on the last segment is a guess (cleared there); only payloads over one write need it.
    public static func encode(command: UInt8, payload: [UInt8], seq: UInt8, version: UInt8,
                              maxPacket: Int) -> [[UInt8]] {
        let isV1 = version == 1
        let header = isV1 ? v1HeaderSize : v0HeaderSize
        let ctrl = version & 0x03
        let total = [UInt8(payload.count >> 8 & 0xFF), UInt8(payload.count & 0xFF)]
        func lengthField(_ count: Int) -> [UInt8] {
            isV1 ? [UInt8((count + 1) >> 8 & 0xFF), UInt8((count + 1) & 0xFF)] : [UInt8((count + 1) & 0xFF)]
        }
        let singleFits = header + payload.count <= maxPacket && (isV1 || payload.count + 1 <= 0xFF)
        if singleFits {
            return [[ctrl, seq, 0x80, 0x00] + total + lengthField(payload.count) + [command] + payload]
        }
        let continuation = isV1 ? v1ContinuationHeaderSize : v0ContinuationHeaderSize
        var firstCapacity = max(1, maxPacket - header)
        if !isV1 { firstCapacity = min(firstCapacity, 0xFE) }
        var laterCapacity = max(1, maxPacket - continuation)
        if !isV1 { laterCapacity = min(laterCapacity, 0xFF) }
        var frames: [[UInt8]] = []
        var offset = 0
        var index = 0
        while offset < payload.count || index == 0 {
            let capacity = index == 0 ? firstCapacity : laterCapacity
            let end = min(payload.count, offset + capacity)
            let chunk = Array(payload[offset..<end])
            let isLast = end >= payload.count
            let control = isLast ? ctrl : ctrl | moreSegments
            if index == 0 {
                frames.append([control, seq, 0x00, 0x00] + total + lengthField(chunk.count) + [command] + chunk)
            } else {
                let field = UInt16(index) | (isLast ? lastSegmentBit : 0)
                let length: [UInt8] = isV1 ? [UInt8(chunk.count >> 8 & 0xFF), UInt8(chunk.count & 0xFF)] : [UInt8(chunk.count)]
                frames.append([control, seq, UInt8(field >> 8), UInt8(field & 0xFF)] + length + chunk)
            }
            offset = end
            index += 1
        }
        return frames
    }
}

/// Reassembles notifications from the light into one message (cmd id + payload) per command.
public struct BriturnFrameDecoder {
    public struct Message: Equatable {
        public let command: UInt8
        public let payload: [UInt8]
        /// Header version of the frame (ctrl bits 0-1).
        public let version: UInt8
    }

    private var command: UInt8 = 0
    private var version: UInt8 = 0
    private var expected = 0
    private var buffer: [UInt8] = []
    private var open = false

    public init() {}

    /// Feeds one notification; returns a message once its last segment arrived.
    public mutating func feed(_ bytes: [UInt8]) -> Message? {
        guard bytes.count >= 4 else { return nil }
        let ver = bytes[0] & 0x03
        let isV1 = ver == 1
        let segment = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        let index = segment & ~BriturnFrame.lastSegmentBit
        let isLast = segment & BriturnFrame.lastSegmentBit != 0
        if index == 0 {
            let header = isV1 ? BriturnFrame.v1HeaderSize : BriturnFrame.v0HeaderSize
            guard bytes.count >= header else { return nil }
            version = ver
            command = bytes[header - 1]
            expected = Int(bytes[4]) << 8 | Int(bytes[5])
            let declared = isV1 ? Int(bytes[6]) << 8 | Int(bytes[7]) : Int(bytes[6])
            let take = min(max(0, declared - 1), bytes.count - header)
            buffer = Array(bytes[header..<(header + take)])
            open = true
        } else {
            guard open else { return nil }
            let header = isV1 ? BriturnFrame.v1ContinuationHeaderSize : BriturnFrame.v0ContinuationHeaderSize
            guard bytes.count >= header else { return nil }
            let declared = isV1 ? Int(bytes[4]) << 8 | Int(bytes[5]) : Int(bytes[4])
            let take = min(declared, bytes.count - header)
            buffer += bytes[header..<(header + take)]
        }
        guard isLast || buffer.count >= expected else { return nil }
        open = false
        let payload = expected > 0 && buffer.count > expected ? Array(buffer.prefix(expected)) : buffer
        return Message(command: command, payload: payload, version: version)
    }
}
