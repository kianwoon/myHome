import Foundation

/// How a change ended, as far as the device's source can tell.
public enum ScheduleOutcome: Equatable, Sendable {
    /// `handle` = the schedule's new handle, for a source whose handles change with the content.
    case confirmed(handle: String?)
    /// Nothing was sent: the device no longer holds the schedule as it was read.
    case outdated
    /// No confirmation; it may still have landed.
    case unconfirmed
    /// The change failed and the device's earlier schedules, `held`, could not be put back.
    case lost(held: [ScheduleSlot])

    /// For a source that only says done or not.
    public init(done: Bool) { self = done ? .confirmed(handle: nil) : .unconfirmed }

    /// The reason a light's change failed, in the light client's word, and what the light held before.
    public init(lightFailure word: String?, held: [ScheduleSlot]) {
        switch word {
        case "outdated": self = .outdated
        case "lost": self = .lost(held: held)
        default: self = .unconfirmed
        }
    }
}

/// What a finished change must tell the user when no row can carry it.
public struct ScheduleNotice: Equatable, Sendable {
    /// Devices that no longer held the schedule as shown, and were left alone.
    public let outdated: [String]
    /// Devices whose earlier schedules could not be put back, with what they held.
    public let lost: [ScheduleMember]
}
