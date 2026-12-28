import Foundation

/// What can be done to one stored timer. Everything it does not name stays as the light holds it.
public enum BriturnTimerChange: Equatable, Sendable {
    case enabled(Bool)
    /// Weekdays count from Monday = 0. `on` nil keeps the stored action, whatever it is.
    case edited(hour: Int, minute: Int, weekdays: Set<Int>, on: Bool?)
    case removed

    func applied(to record: BriturnTimerRecord) throws -> BriturnTimerRecord {
        switch self {
        case .enabled(let on): return record.switched(on: on)
        case .removed: return BriturnTimerRecord(index: record.index, flag: 0, hour: 0, minute: 0, second: 0,
                                                 days: 0, action: [])
        case .edited(let hour, let minute, let weekdays, let on):
            return try Self.edited(record, hour: hour, minute: minute, weekdays: weekdays, on: on)
        }
    }

    private static func edited(_ record: BriturnTimerRecord, hour: Int, minute: Int, weekdays: Set<Int>,
                               on: Bool?) throws -> BriturnTimerRecord {
        let days = BriturnWire.dayMasks.indices.filter(weekdays.contains).map { BriturnWire.dayMasks[$0].mask }
        guard (0..<BriturnWire.hoursPerDay).contains(hour), (0..<BriturnWire.minutesPerHour).contains(minute),
              !days.isEmpty else {
            throw BriturnLANError("a light's timer needs a time and at least one day")
        }
        return BriturnTimerRecord(index: record.index, flag: record.flag, hour: UInt8(hour), minute: UInt8(minute),
                                  second: record.second, days: days.reduce(0, |),
                                  action: on.map(BriturnTimers.powerAction) ?? record.action)
    }
}

extension BriturnTimerRecord {
    /// The record's own bytes as text: a change names the exact timer the user saw.
    public var handle: String { body.map { String(format: "%02x", $0) }.joined() }

    /// Nil unless `handle` is one whole record.
    public init?(handle: String) {
        let digits = Array(handle)
        guard digits.count.isMultiple(of: 2) else { return nil }
        let bytes = stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(digits[$0...($0 + 1)]), radix: 16) }
        guard bytes.count * 2 == digits.count, let record = Self.first(in: bytes[...]),
              record.body.count == bytes.count else { return nil }
        self = record
    }
}
