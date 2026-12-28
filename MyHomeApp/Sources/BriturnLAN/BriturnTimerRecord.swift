import Foundation

/// One slot of the E0 timer table exactly as the light holds it, so a slot this client cannot
/// describe (scene, colour, paused) can still be written back unchanged.
public struct BriturnTimerRecord: Equatable, Codable, Sendable {
    public let index: UInt8
    public let flag: UInt8
    public let hour: UInt8
    public let minute: UInt8
    public let second: UInt8
    public let days: UInt8
    public let action: [UInt8]

    public var isEmpty: Bool {
        flag == 0 || Int(hour) >= BriturnWire.hoursPerDay || Int(minute) >= BriturnWire.minutesPerHour
    }

    public var isOn: Bool { flag == BriturnWire.e0Enabled }

    /// The same timer, running or paused; an empty slot stays empty.
    public func switched(on: Bool) -> BriturnTimerRecord {
        guard !isEmpty else { return self }
        return BriturnTimerRecord(index: index, flag: on ? BriturnWire.e0Enabled : BriturnWire.e0Paused,
                                  hour: hour, minute: minute, second: second, days: days, action: action)
    }

    /// The record's bytes, the same in the table and in the frame that stores it.
    var body: [UInt8] { [index, flag, hour, minute, second, days, UInt8(action.count)] + action }

    /// The `E0 05` frame that stores this slot.
    var frame: [UInt8] { BriturnWire.e0Set + body }

    /// The record `bytes` starts with; nil while incomplete.
    static func first(in bytes: ArraySlice<UInt8>) -> BriturnTimerRecord? {
        let head = Array(bytes.prefix(BriturnWire.e0RecordHead))
        guard head.count == BriturnWire.e0RecordHead else { return nil }
        let action = bytes.dropFirst(head.count).prefix(Int(head[6]))
        guard action.count == Int(head[6]) else { return nil }
        return BriturnTimerRecord(index: head[0], flag: head[1], hour: head[2], minute: head[3],
                                  second: head[4], days: head[5], action: Array(action))
    }

    /// The six records of an `E0 06` table; nil while incomplete or not an E0 reply.
    static func table(_ buf: [UInt8]) -> [BriturnTimerRecord]? {
        guard buf.starts(with: BriturnWire.e0Query) else { return nil }
        var rest = buf.dropFirst(BriturnWire.e0TableHead)
        var records: [BriturnTimerRecord] = []
        for _ in 0..<BriturnWire.timerCount {
            guard let record = first(in: rest) else { return nil }
            records.append(record)
            rest = rest.dropFirst(record.body.count)
        }
        return records
    }
}
