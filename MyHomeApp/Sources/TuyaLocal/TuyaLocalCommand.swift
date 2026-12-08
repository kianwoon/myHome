import Foundation

/// Tuya command ids (tinytuya/core/command_types.py) this client uses.
enum TuyaLocalCommand {
    static let sessionKeyStart: UInt32 = 3
    static let sessionKeyResponse: UInt32 = 4
    static let sessionKeyFinish: UInt32 = 5
    static let status: UInt32 = 8
    static let heartBeat: UInt32 = 9
    static let dpQuery: UInt32 = 0x0a
    static let controlNew: UInt32 = 0x0d
    static let dpQueryNew: UInt32 = 0x10
    static let updateDps: UInt32 = 0x12
    static let lanExtStream: UInt32 = 0x40

    /// header.NO_PROTOCOL_HEADER_CMDS: commands sent without the 3.x header.
    static let withoutVersionHeader: Set<UInt32> = [
        dpQuery, dpQueryNew, updateDps, heartBeat,
        sessionKeyStart, sessionKeyResponse, sessionKeyFinish, lanExtStream
    ]
}

/// Frame constants (tinytuya/core/header.py).
enum TuyaLocalFrame {
    static let prefix55AA: [UInt8] = [0x00, 0x00, 0x55, 0xaa]
    static let suffix55AA: [UInt8] = [0x00, 0x00, 0xaa, 0x55]
    static let prefix6699: [UInt8] = [0x00, 0x00, 0x66, 0x99]
    static let suffix6699: [UInt8] = [0x00, 0x00, 0x99, 0x66]
    /// 55AA header: prefix, seqno, cmd, length (4 x uint32).
    static let header55AA = 16
    /// 6699 header: prefix, unknown (uint16), seqno, cmd, length.
    static let header6699 = 18
    static let retcodeSize = 4
    static let suffixSize = 4
    /// The CRC32 field of a pre-3.4 55AA frame (only used to size the first read).
    static let crc32Size = 4
    /// The unknown uint16 of a 6699 header, as written by tinytuya.
    static let unknown6699: UInt16 = 0
    /// "3.x" + 12 zero bytes (PROTOCOL_3x_HEADER) trails the version marker.
    static let versionHeaderZeros = 12
}
